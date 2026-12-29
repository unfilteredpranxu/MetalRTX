// MetalRTX.mm — Phase 1+2+3 Custom Metal Runtime, Verified VV G-Buffer & Matrices (v0.8.0)
//
// Features:
//   - Zero Vibrant Visuals dependency.
//   - Non-jailbroken W^X safe: ONLY Objective-C method_exchangeImplementations
//     + fishhook for MTLCreateSystemDefaultDevice. NO Dobby, NO CydiaSubstrate,
//     NO inline ARM64 patching, NO JIT.
//   - ZERO non-trivial C++ global constructors (lazy heap singletons only).
//   - Verified MCPE 26.70 A16 frame graph interception (Passes 1..10 -> offscreen
//     Private targets; Pass 11 Load+Clear -> custom post-process + optional
//     MTLFXSpatialScaler -> Passes 12..13 Hand/HUD native on real drawable).
//   - Embedded MSL Dual-Kawase Bloom + Atmospheric Fog + ACES Filmic + Vibrance
//     + Depth-Aware Sharpening/Vignette, cached in MTLBinaryArchive.
//   - Safe fallback: shader errors write Documents/metalrtx_error.txt and pass
//     frames through untouched.
//   - Keeps on-demand 1-frame logger accessible via the MRTX menu Dump Frame button.

#import "MetalRTX.h"
#import "MetalRTXMenu.h"
#import "MRTXPackManager.h"
#import "MetalRTXShaders.h"
#import "MetalRTXPlanBClassifier.h"
#import "MetalRTXPlanBMath.h"
#include "MetalRTXPlanBPipeline.h"
#include <functional>
#include "Vendor/fishhook.h"

#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <sys/utsname.h>

#if __has_include(<MetalFX/MetalFX.h>)
#import <MetalFX/MetalFX.h>
#define MRTX_HAS_METALFX_HEADERS 1
#else
#define MRTX_HAS_METALFX_HEADERS 0
#endif

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <utility>
#include <vector>

// ---------------------------------------------------------------------------
// Objective-C Resource Container (ARC-managed, zero static C++ constructors)
// ---------------------------------------------------------------------------

@interface MRTXRenderResources : NSObject
@property (nonatomic, strong) id<MTLDevice> device;
@property (nonatomic, strong) id<MTLLibrary> shaderLibrary;
@property (nonatomic, strong) id<MTLBinaryArchive> binaryArchive;
@property (nonatomic, strong) id<MTLSamplerState> linearSampler;
@property (nonatomic, strong) id<MTLSamplerState> nearestSampler;
@property (nonatomic, strong) id<MTLSamplerState> packMipLinear;
@property (nonatomic, strong) id<MTLSamplerState> packMipNearest;
@property (nonatomic, strong) id<MTLComputePipelineState> materialProbePSO;
@property (nonatomic, strong) id<MTLComputePipelineState> daylightPSO;

@property (nonatomic, strong) id<MTLRenderPipelineState> bloomExtractPSO;
@property (nonatomic, strong) id<MTLRenderPipelineState> kawaseDownPSO;
@property (nonatomic, strong) id<MTLRenderPipelineState> kawaseUpPSO;
@property (nonatomic, strong) id<MTLRenderPipelineState> compositePSO;
@property (nonatomic, strong) id<MTLRenderPipelineState> quadCopyPSO;
@property (nonatomic, strong) id<MTLRenderPipelineState> rgba16fCopyPSO;
@property (nonatomic, strong) id<MTLRenderPipelineState> depthCopyPSO;
@property (nonatomic, strong) id<MTLRenderPipelineState> normalWaterPSO;
@property (nonatomic, strong) id<MTLRenderPipelineState> ssShadowPSO;
@property (nonatomic, strong) id<MTLRenderPipelineState> synthGBufferPSO;
@property (nonatomic, assign) uint64_t synthMRTKey;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, id<MTLRenderPipelineState>> *seedCopyPSOs;
@property (nonatomic, strong) NSMutableArray<id<MTLTexture>> *extraSynthSinks;
@property (nonatomic, strong) id<MTLRenderPipelineState> planBDepthMergePSO;
@property (nonatomic, strong) id<MTLDepthStencilState> planBDepthWriteState;
@property (nonatomic, strong) id<MTLDepthStencilState> planBDepthReadOnlyState;
@property (nonatomic, strong) id<MTLDepthStencilState> planBDepthMergeState;
@property (nonatomic, strong) id<MTLRenderPipelineState> vvGbufBridgePSO;
@property (nonatomic, strong) id<MTLRenderPipelineState> vvDebugViewPSO;
@property (nonatomic, strong) id<MTLRenderPipelineState> gbufDebugViewPSO;
@property (nonatomic, strong) id<MTLComputePipelineState> probePSO;
@property (nonatomic, strong) id<MTLComputePipelineState> depthProbePSO;
@property (nonatomic, strong) id<MTLComputePipelineState> texDepthProbePSO;
@property (nonatomic, strong) id<MTLComputePipelineState> vvExpPSO;
@property (nonatomic, strong) id<MTLBuffer> vvExpReadbackBuf;
@property (nonatomic, assign) MTLPixelFormat psoColorFormat;
@property (nonatomic, assign) BOOL pipelinesReady;
@property (nonatomic, assign) BOOL compileFailed;

@property (nonatomic, strong) id<MTLTexture> worldColor;
@property (nonatomic, strong) id<MTLTexture> worldDepth;
@property (nonatomic, strong) id<MTLTexture> opaqueDepthTex;     // depthtex1 (R32Float pre-water)
@property (nonatomic, strong) id<MTLTexture> planBDepthTex;      // dedicated D32F replay depth
@property (nonatomic, strong) id<MTLTexture> planBSyncedDepthTex;// merged D32F min(planBDepth, worldDepth)
@property (nonatomic, strong) id<MTLTexture> gbufNormalWaterTex; // colortex1 (RGBA16Float normal + water mask)
@property (nonatomic, strong) id<MTLTexture> ssShadowTex;        // half-res RGBA16Float SS directional contact shadow
@property (nonatomic, strong) id<MTLTexture> synthDiscardTex;    // RGBA16Float unique sink for overlapping synth MRT slots
@property (nonatomic, strong) id<MTLTexture> vvOpaqueDepthTex;   // R32Float snapshot of VV P10 opaque depth
@property (nonatomic, strong) id<MTLTexture> vvPostWaterDepthTex;// R32Float snapshot of VV P12 post-water depth
@property (nonatomic, strong) id<MTLTexture> vvShadowR32Tex;     // R32Float copy of VV shadow cascade 0 for texture2d<float>
@property (nonatomic, strong) id<MTLTexture> vvShadowSlice0View; // cached 2D slice-0 view of VV 2048x2048 Depth32Float 2DArray
@property (nonatomic, assign) uintptr_t vvShadowArraySourcePtr;  // source pointer for cached view invalidation
@property (nonatomic, strong) id<MTLTexture> vvGbufC0;           // same-frame ref: VV RGBA16Uint
@property (nonatomic, strong) id<MTLTexture> vvGbufC1;           // same-frame ref: VV RGBA8Unorm (albedo)
@property (nonatomic, strong) id<MTLTexture> vvGbufC2;           // same-frame ref: VV RGBA16Float (world normals)
@property (nonatomic, strong) id<MTLTexture> vvOpaqueDepthRaw;   // same-frame ref: VV D32F_S8 opaque depth
@property (nonatomic, strong) id<MTLTexture> vvPostWaterDepthRaw;// same-frame ref: VV D32F_S8 post-water depth
@property (nonatomic, strong) id<MTLTexture> vvLitHDRTex;        // RGBA16Float snapshot of final full-res pre-blit VV HDR (P74)
@property (nonatomic, strong) id<MTLTexture> shadowWhiteTex;     // 1x1 RGBA16Float (1.0,1.0,1.0,1.0) unshadowed daylight
@property (nonatomic, strong) id<MTLTexture> depthWhiteTex;      // 1x1 R32Float (1.0) far-plane fallback
@property (nonatomic, strong) id<MTLTexture> neutralNormalTex;   // 1x1 RGBA8Unorm (128,128,255,255) flat normal fallback
@property (nonatomic, strong) id<MTLTexture> neutralSpecularTex; // 1x1 RGBA8Unorm (0,0,0,0) dielectric specular fallback
@property (nonatomic, strong) id<MTLTexture> vvMCEntityZeroTex;  // 1x1 R8Uint (0) mc_Entity fallback
@property (nonatomic, strong) id<MTLTexture> noise256Tex;        // 256x256 RGBA8Unorm procedural noise fallback
@property (nonatomic, strong) id<MTLTexture> bloomA; // half res (RGBA16Float)
@property (nonatomic, strong) id<MTLTexture> bloomB; // quarter res (RGBA16Float)
@property (nonatomic, strong) id<MTLTexture> bloomC; // eighth res (RGBA16Float)
@property (nonatomic, strong) id<MTLTexture> postOut; // render res (if MetalFX active)
@property (nonatomic, strong) id<MTLTexture> upscaleOut; // full res (if drawable lacks scaler usage)

@property (nonatomic, assign) NSUInteger renderW;
@property (nonatomic, assign) NSUInteger renderH;
@property (nonatomic, assign) NSUInteger fullW;
@property (nonatomic, assign) NSUInteger fullH;
@property (nonatomic, assign) MTLPixelFormat worldColorFormat;
@property (nonatomic, assign) MTLPixelFormat worldDepthFormat;

@property (nonatomic, strong) id spatialScaler;
@property (nonatomic, assign) BOOL spatialScalerSupported;
@property (nonatomic, copy) NSString *planBScalerStatus;
@property (nonatomic, assign) BOOL spatialScalerChecked;
@property (nonatomic, assign) NSUInteger scalerInputW;
@property (nonatomic, assign) NSUInteger scalerInputH;
@property (nonatomic, assign) NSUInteger scalerOutputW;
@property (nonatomic, assign) NSUInteger scalerOutputH;
@property (nonatomic, assign) MTLPixelFormat scalerFormat;
@end

@implementation MRTXRenderResources
@end

namespace {

// Forward declaration for Plan B strict mutual exclusion (defined in Plan B block below).
std::atomic<int> &planBModeAtomic();
static inline bool planBModeActive() {
    const int m = planBModeAtomic().load(std::memory_order_relaxed);
    return m >= 1 && m <= 3;
}

struct PlanBLiveCameraFrame {
    PlanBCameraMatrices mats{};
    float position[3] = {};
    float time = 0;
    float fog[4] = {};
    bool sectionRelative = false;
    bool positionValid = false;
    uint32_t frameId = 0;
    bool valid = false;
};
bool planBCopyRecentLiveCamera(PlanBLiveCameraFrame &out);

constexpr size_t kPlanBMaxRecordedDraws = 4096;

struct PlanBRecordedDraw {
    id<MTLBuffer> vb0 = nil;
    NSUInteger vb0Offset = 0;
    id<MTLBuffer> vb1 = nil;
    NSUInteger vb1Offset = 0;
    id<MTLBuffer> indexBuffer = nil;
    NSUInteger indexBufferOffset = 0;
    MTLIndexType indexType = MTLIndexTypeUInt16;
    NSUInteger indexCount = 0;
    MTLPrimitiveType primitiveType = MTLPrimitiveTypeTriangle;
    NSUInteger instanceCount = 1;
    NSInteger baseVertex = 0;
    NSUInteger baseInstance = 0;
    id<MTLTexture> tex0 = nil;
    id<MTLTexture> tex1 = nil;
    planb::Route route = planb::Route::Ignore;
    float actorLight[2] = {-1.f,-1.f};
    id<MTLTexture> tex2 = nil;
    id<MTLSamplerState> samplers[3] = {};
    uint8_t poseCount = 0;
    id<MTLRenderPipelineState> overlayPSO = nil;
    id<MTLBuffer> overlayFragment = nil;
    NSUInteger overlayOffset = 0;
    uint8_t drawKind = 0; // 0=plain, 1=inst, 2=instBase
    MTLCullMode cullMode = MTLCullModeNone;
    MTLWinding frontFacingWinding = MTLWindingClockwise;
};

std::atomic<bool> &planBHasActivePack();
std::atomic<bool> &planBInWorld();
std::atomic<uint64_t> &planBHookedDraws();
std::atomic<uint64_t> &planBSkippedDraws();
std::atomic<uint32_t> &planBLastFrameHookedDraws();
void planBClearRecordedDraws();
std::vector<PlanBRecordedDraw> planBTakeRecordedDraws(uint32_t *outSkippedNoTex);
void planBMaybeEmitGBufTelemetry(bool enabled,
                                 uint32_t opCount,
                                 uint32_t atCount,
                                 uint32_t trCount,
                                 uint32_t skippedNoTex,
                                 bool depthSync);
void univMaybeEmitGBufTelemetry(bool enabled,
                                uint32_t terrainCount,
                                uint32_t waterCount,
                                uint32_t skippedNoTex,
                                bool depthSync,
                                uint32_t persistMask);
BOOL encodePlanBGBufferReplay(id<MTLCommandBuffer> cmdBuf,
                              const metalrtx::MRTXSynthGBufferUniforms &su,
                              const std::vector<PlanBRecordedDraw> &draws,
                              id<MTLTexture> outScene,
                              id<MTLTexture> outLightmap,
                              id<MTLTexture> outNormal,
                              id<MTLTexture> outMaterial,
                              uint32_t *outOpCount,
                              uint32_t *outAtCount,
                              uint32_t *outTrCount,
                              BOOL *outDepthSynced);
BOOL encodeUniversalGBufferReplay(id<MTLCommandBuffer> cmdBuf,
                                  MRTXCompiledPack *pack,
                                  const metalrtx::MRTXFrameUniforms &fu,
                                  const metalrtx::MRTXExtendedUniforms &eu,
                                  const metalrtx::MRTXShadowUniforms &shu,
                                  const std::vector<PlanBRecordedDraw> &draws,
                                  id<MTLTexture> __strong *activeColortex,
                                  bool *pingFlip,
                                  const std::function<BOOL(planb::Stage)> &encodeStage,
                                  uint32_t &dirtyMips,
                                  bool probeFrame, int debugMode,
                                  uint32_t *outWrittenMask,
                                  uint32_t *outTerrainCount,
                                  uint32_t *outWaterCount,
                                  BOOL *outDepthSynced);

// ---------------------------------------------------------------------------
// Constants
// ---------------------------------------------------------------------------

constexpr size_t kMaxTrackedSlots = 32;
constexpr size_t kMaxRecordedDrawsPerPass = 250;
constexpr size_t kMaxPassesPerFrame = 128;

constexpr NSInteger kGPUFamilyApple7 = 1007;
constexpr NSInteger kGPUFamilyApple8 = 1008;
constexpr NSInteger kGPUFamilyApple9 = 1009;
constexpr NSInteger kGPUFamilyCommon3 = 3003;
constexpr NSInteger kGPUFamilyMac2 = 2002;

// Verified Bedrock 26.70 _Global ([[buffer(0)]]) byte offsets (METALRTX_V2_RE_SPEC.md Section 1).
constexpr size_t kP06GlobalMinBytes               = 0x390; // 912B (full struct 928B)
constexpr size_t kP06OffLightDiffuse              = 0x000; // Fragment only
constexpr size_t kP06OffLightWorldDir             = 0x010; // Fragment only
constexpr size_t kP06OffViewProj                  = 0x1c0;
constexpr size_t kP06OffInvProj                   = 0x200;
constexpr size_t kP06OffView                      = 0x250;
constexpr size_t kP06OffProj                      = 0x290;
constexpr size_t kP06OffInvViewProj               = 0x2d0;
constexpr size_t kP06OffInvView                   = 0x310;
constexpr size_t kP06OffPrevViewProj              = 0x350;

constexpr size_t kDirLightMinBytes                = 0x810; // 2064B (full struct 2512B)
constexpr size_t kDirLightOffDiffuse              = 0x0d0;
constexpr size_t kDirLightOffCascadeShadowProj0   = 0x160;
// Also in DirectionalLightingPass _Global: u_viewProj=0x360, u_prevViewProj=0x810,
// u_invProj=0x850, u_invViewProj=0x8d0, u_invView=0x910.
constexpr size_t kDirLightOffView                 = 0x4d0;
constexpr size_t kDirLightOffLightWorldDir        = 0x5a0;
constexpr size_t kDirLightOffCascadeShadowInvProj0 = 0x5e0;
constexpr size_t kDirLightOffShadowDir            = 0x800;
constexpr size_t kDirLightOffProj                 = 0x890;

// Pass-level mc_Entity IDs matching SEUS-Renewed-v1.0.1 composite2.fsh:
//   0=sky, 1=terrain (P06), 2=foliage (P07), 5=entity (P08), 6=water (P42/P43).

// ---------------------------------------------------------------------------
// Pure Value Structs for Logger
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
    int32_t index = -1;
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
    uint64_t count = 0;
    NSUInteger indexType = 0;
    uint64_t instanceCount = 0;
    int64_t vertexStartOrBaseVertex = 0;
    uint64_t baseInstance = 0;
    std::string pipelineLabel;
    uint64_t pipelineHash = 0;
    std::vector<BufferBinding> vertexBuffers;
    std::vector<BufferBinding> fragmentBuffers;
    std::vector<TextureBinding> fragmentTextures;
    NSDictionary *__strong worldSignature = nil;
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
    uint32_t worldPass = 0;
    bool renderChunk = false, actor = false;
    NSDictionary *__strong layout = nil;
    NSDictionary *__strong depthState = nil;
    id<MTLBuffer> __strong vb0 = nil;
    NSData *__strong inlineVB0 = nil;
    id<MTLBuffer> __strong actorVB1 = nil;
    id<MTLBuffer> __strong actorFB0 = nil;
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

struct UniformSample {
    uint32_t passIndex = 0;
    uint32_t drawIndex = 0;
    std::string stage;
    uint32_t index = 0;
    uint64_t length = 0;
    uint64_t offset = 0;
    NSUInteger storageMode = 0;
    bool isBytes = false;
    uint32_t nonFiniteCount = 0;
    std::vector<float> floats;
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
    std::vector<UniformSample> uniformSamples;
};

struct ActiveWorldFrame {
    bool inWorld = false;
    bool isScaledDown = false;
    bool isDepthReversed = false;
    bool opaqueDepthCaptured = false;
    bool pendingOpaqueDepth = false;
    bool hasLiveMatrices = false;
    bool hasLiveCamBasis = false;
    bool hasLiveCamPos = false;
    bool hasLiveShadowMat = false;
    bool hasLivePrevViewProj = false;
    bool hasLiveEyeBrightness = false;
    bool hasLiveFrameTime = false;
    bool vvActive = false;
    uint32_t worldOrdinal = 0;
    float discTicks = -1.f, starTicks = -1.f;
    const char *discName = nullptr;
    const char *timeSource = "unobserved";
    float skyLuma = -1.f, lightmapLuma = -1.f;
    unsigned weatherDraws = 0, cloudDraws = 0, domeDraws = 0;
    float highestSectionTop = -4096.f;
    bool eyeBelowFluid = false;
    bool reusingHistory = false;
    float fluidDistance = -1.f;
    float planBFog[4] = {};
    bool sectionRelative = false;
    uint32_t vvCamStaleFrames = 0;
    uint32_t vvSkippedPasses = 0;
    uint32_t vvSkippedDraws = 0;
    uint32_t vvWaterPreserved = 0;
    uint32_t vvP06Count = 0;
    uint32_t vvP07Count = 0;
    uint32_t vvP08Count = 0;
    uint32_t vvP42Count = 0;
    uint32_t vvP43Count = 0;
    uint32_t projOffset = 0;
    uint32_t shadowOffset = 0;
    float projFovDeg = 0.0f;
    char projSrc[32] = "fallback70";
    char mvSrc[32] = "identity";
    char shadowSrc[32] = "fallbackOrtho";
    float vvExpGain = 1.0f;
    float liveEyeSky = 240.0f;
    float liveEyeBlock = 0.0f;
    const void *origColorPtr = nullptr;
    const void *origDepthPtr = nullptr;
    NSUInteger fullW = 0;
    NSUInteger fullH = 0;
    NSUInteger renderW = 0;
    NSUInteger renderH = 0;
    double scaleX = 1.0;
    double scaleY = 1.0;
    double startTime = 0.0;
    float liveFrameTime = 0.0f;
    float liveViewProj[16] = {};
    float liveInvViewProj[16] = {};
    float livePrevViewProj[16] = {};
    float liveCamBasis[9] = {};
    float liveFullView[16] = {};
    bool hasLiveFullView = false;
    bool hasLiveNearFar = false;
    float liveNearPlane = 0.025f;
    float liveFarPlane = 512.0f;
    float liveCamPos[3] = {0.0f, 64.0f, 0.0f};
    float liveShadowMV[16] = {};
    float liveShadowMVInv[16] = {};
    float liveShadowProj[16] = {};
    float liveShadowProjInv[16] = {};
    bool hasLiveShadowDir = false;
    float liveShadowDir[3] = {0.38f, 0.80f, 0.46f};
    bool hasLiveLightDir = false;
    float liveLightDir[3] = {0.38f, 0.80f, 0.46f};
    float liveLightColor[4] = {1.0f, 1.0f, 1.0f, 1.0f};
    MTLPixelFormat colorFormat = MTLPixelFormatBGRA8Unorm;
    MTLPixelFormat depthFormat = MTLPixelFormatDepth32Float_Stencil8;
    MetalRTXSettingsSnapshot settings = {YES, 0.35f, 0.35f, 1.05f, 0.20f, 1.0f, YES, NO, 0, 0, 1.00f, YES, NO, 0, NO, 0, NO, 0};
};

struct LiveEnvTracker {
    planb::TemporalHistory planBHistory;
    double lastUpdateTime = 0.0;
    double autoStartTime = 0.0;
    float lastSolarTicks = -1.f;
    float skyLuma = -1.f, lightmapLuma = -1.f;
    uint64_t solarPack = 0, solarSerial = 0, completedSolarSerial = 0;
    float rainStrength = 0.0f;
    float wetness = 0.0f;
    float thunderStrength = 0.0f;
    float eyeSmooth[2] = {240.0f, 240.0f};
    bool hasPrevMatrices = false;
    float prevProj[16] = {};
    float prevModelView[16] = {};
    float prevCamPos[4] = {0.0f, 64.0f, 0.0f, 1.0f};
    // Persistent VV carry-forward state (survives cubemap-shift frames).
    bool hasCarriedVVCamPos = false;
    float carriedVVCamPos[3] = {0.0f, 64.0f, 0.0f};
    uint32_t vvCamStaleFrames = 0;
    bool hasCarriedVVProj = false;
    float carriedVVProj[16] = {};
    float carriedVVProjInv[16] = {};
    float carriedVVProjFovDeg = 0.0f;
    uint32_t carriedVVProjOffset = 0;
    char carriedVVProjSrc[32] = "fallback70";
    uint32_t vvProjStaleFrames = 0;
    bool hasCarriedVVView = false;
    float carriedVVView[9] = {};
    float carriedVVFullView[16] = {};
    char carriedVVMVSrc[32] = "identity";
    uint32_t vvViewStaleFrames = 0;
    bool hasCarriedVVShadowMat = false;
    float carriedVVShadowMV[16] = {};
    float carriedVVShadowMVInv[16] = {};
    float carriedVVShadowProj[16] = {};
    float carriedVVShadowProjInv[16] = {};
    uint32_t carriedVVShadowOffset = 0;
    char carriedVVShadowSrc[32] = "fallbackOrtho";
    uint32_t vvShadowMatStaleFrames = 0;
    bool hasCarriedVVShadowDir = false;
    float carriedVVShadowDir[3] = {0.38f, 0.80f, 0.46f};
    bool hasCarriedVVLightDir = false;
    float carriedVVLightDir[3] = {0.38f, 0.80f, 0.46f};
    float carriedVVLightColor[4] = {1.0f, 1.0f, 1.0f, 1.0f};
    bool hasVVExpGain = false;
    float vvExpGain = 1.0f;
    bool hasVVEye = false;
    float vvEyeSky = 240.0f;
    float vvEyeBlock = 0.0f;
};

struct PassGraphEntry {
    uint32_t passIndex = 0;
    std::string label;
    uint32_t colorCount = 0;
    std::string colorDesc;
    bool hasDepth = false;
    std::string depthDesc;
    uint32_t drawCount = 0;
    bool isInternal = false;
};

struct VVProbeActiveEnc {
    __weak id<MTLCommandBuffer> cmdBuf = nil;
    id<MTLTexture> c0 = nil;
    id<MTLTexture> c1 = nil;
    id<MTLTexture> c2 = nil;
    id<MTLTexture> depth = nil;
    NSUInteger colorCount = 0;
    MTLPixelFormat c0Fmt = MTLPixelFormatInvalid;
    MTLPixelFormat c1Fmt = MTLPixelFormatInvalid;
    MTLPixelFormat c2Fmt = MTLPixelFormatInvalid;
    MTLPixelFormat dFmt = MTLPixelFormatInvalid;
    MTLStoreAction c0Store = MTLStoreActionUnknown;
    MTLStoreAction c1Store = MTLStoreActionUnknown;
    MTLStoreAction c2Store = MTLStoreActionUnknown;
    MTLStoreAction dStore = MTLStoreActionUnknown;
    NSUInteger cW = 0, cH = 0;
    NSUInteger dW = 0, dH = 0;
    uint32_t drawCount = 0;
};

struct VVProbeCaptureData {
    std::string tag;
    bool seenShadow0 = false;
    bool hasOpaque = false;
    bool hasShadow0 = false;
    bool hasPostWater = false;
    bool frameFinished = false;
    bool flushed = false;
    int pendingCmdBufs = 0;
    std::unordered_set<uintptr_t> attachedCmdBufs;

    id<MTLBuffer> opaqueC0Buf = nil;
    id<MTLBuffer> opaqueC1Buf = nil;
    id<MTLBuffer> opaqueC2Buf = nil;
    id<MTLBuffer> opaqueDepthBuf = nil;
    id<MTLBuffer> postWaterDepthBuf = nil;
    id<MTLBuffer> shadow0Buf = nil;

    NSUInteger opaqueW = 0, opaqueH = 0;
    NSUInteger shadowW = 0, shadowH = 0;
    NSUInteger postWaterW = 0, postWaterH = 0;
    uint32_t opaqueDraws = 0, shadowDraws = 0, postWaterDraws = 0;
    std::string opaqueNote;
    std::string shadowNote;
    std::string postWaterNote;

    bool hasP38FragBuf0 = false;
    uint64_t p38BufOffset = 0;
    uint64_t p38BufLength = 0;
    float p38FragBuf0[64] = {};
};

struct VVLiveState {
    bool activeThisFrame = false;
    bool seenShadowThisFrame = false;
    bool seenWaterPrepassThisFrame = false;
    bool sawDirLightThisFrame = false;
    bool p06MatchedThisFrame = false;
    bool p47MatchedThisFrame = false;
    bool shadow0CapturedThisFrame = false;
    bool opaqueDepthCopied = false;
    bool postWaterDepthCopied = false;
    bool vvPostProcessedThisFrame = false;
    bool hasVVCamPos = false;
    float vvCamPos[3] = {0.0f, 64.0f, 0.0f};
    bool hasVVProj = false;
    bool projLockedVerified = false;
    float vvProj[16] = {};
    float vvProjInv[16] = {};
    float vvProjFovDeg = 0.0f;
    uint32_t vvProjOffset = 0;
    char vvProjSrc[32] = "fallback70";
    bool hasVVViewProj = false;
    float vvViewProj[16] = {};
    bool hasVVPrevViewProj = false;
    float vvPrevViewProj[16] = {};
    bool hasVVView = false;
    bool viewLockedVerified = false;
    float vvView[9] = {};
    float vvFullView[16] = {};
    char vvMVSrc[32] = "identity";
    bool hasVVShadowMat = false;
    float vvShadowMV[16] = {};
    float vvShadowMVInv[16] = {};
    float vvShadowProj[16] = {};
    float vvShadowProjInv[16] = {};
    uint32_t vvShadowOffset = 0;
    char vvShadowSrc[32] = "fallbackOrtho";
    bool hasVVShadowDir = false;
    float vvShadowDir[3] = {0.38f, 0.80f, 0.46f};
    bool hasVVLightDir = false;
    float vvLightDir[3] = {0.38f, 0.80f, 0.46f};
    float vvLightColor[4] = {1.0f, 1.0f, 1.0f, 1.0f};
    uint32_t vvFramePassCounter = 0;
    uint32_t vvP06Count = 0;
    uint32_t vvP07Count = 0;
    uint32_t vvP08Count = 0;
    uint32_t vvP42Count = 0;
    uint32_t vvP43Count = 0;
    uint32_t vvSkippedPasses = 0;
    uint32_t vvSkippedDraws = 0;
    uint32_t vvUIPassesPreserved = 0;
    int32_t idxP06 = -1, idxP07 = -1, idxP08 = -1, idxP18 = -1;
    int32_t idxP42 = -1, idxP43 = -1, idxDirLight = -1;
    int32_t idxBloomFirst = -1, idxBloomLast = -1, idxTonemap = -1, idxUIFirst = -1;
    id<MTLBuffer> p06VertexBufs[4] = {nil, nil, nil, nil};
    id<MTLBuffer> p06FragBufs[4] = {nil, nil, nil, nil};
    id<MTLBuffer> p38FragBufs[4] = {nil, nil, nil, nil};
    id<MTLTexture> c0 = nil;
    id<MTLTexture> c1 = nil;
    id<MTLTexture> c2 = nil;
    id<MTLTexture> opaqueDepthRaw = nil;
    id<MTLTexture> postWaterDepthRaw = nil;
    id<MTLTexture> shadowArrayRaw = nil;
    id<MTLTexture> litHDRRaw = nil;
    NSUInteger gbufW = 0, gbufH = 0;
};

// Pure signature-based VV pass classification (never relies on hardcoded pass indices).
enum class VVPassClass : int {
    Keep = 0,
    GeometryPrepass = 1,       // P06/P07/P08 opaque or P42 WaterPrepass::DoWaterSurfaceBuffer (NEVER skip)
    WaterDepthNormal = 2,      // P43 WaterPrepass::DepthAndNormal / post-water depth (NEVER skip)
    ShadowCascade0 = 3,        // P18 2048x2048 Depth32Float primary shadow (NEVER skip)
    DeferredDirectionalLight = 4, // DirectionalLightingPass (capture 0x160/0x800 BEFORE skipping draw)
    DeferredRedundant = 5,     // P39-P41 / P44-P56 deferred lighting/SSR/volumetrics/caustics (skippable)
    BloomPyramid = 6,          // P57-P68 12-pass bloom pyramid (skippable)
    CompositeTonemap = 7,      // P69-P70 RTXPostFX.ToneMapping -> drawable (NEVER skip)
    UIOrHUD = 8,               // P71-P72 UI / HUD / Renoir / ImGui (NEVER skip)
    AtlasOrMipUpdate = 9       // P73 Atlas / texture / mipmap updates (NEVER skip)
};

struct VVPassDescSig {
    uint32_t colorCount = 0;
    NSUInteger c0Fmt = 0, c1Fmt = 0, c2Fmt = 0;
    NSUInteger c0Type = 0, c1Type = 0, c2Type = 0;
    NSUInteger c0W = 0, c0H = 0;
    NSUInteger c1W = 0, c1H = 0;
    NSUInteger c2W = 0, c2H = 0;
    bool hasDepth = false;
    NSUInteger dFmt = 0;
    NSUInteger dW = 0, dH = 0;
    NSUInteger c0Load = 0;
    bool c0IsDrawable = false;
    bool hasSeenShadow = false;
    bool sawDirLight = false;
    NSUInteger gbufW = 0, gbufH = 0;
    const char *label = nullptr;
};

struct GeomVertexAttrRec {
    NSUInteger format = 0;
    NSUInteger offset = 0;
    NSUInteger bufferIndex = 0;
};

struct GeomVertexLayoutRec {
    uint64_t hash = 0;
    char label[64] = {};
    NSUInteger colorFmts[4] = {};
    NSUInteger depthFmt = 0;
    uint8_t layoutCount = 0;
    NSUInteger strides[8] = {};
    NSUInteger stepFuncs[8] = {};
    uint8_t attrCount = 0;
    GeomVertexAttrRec attrs[16] = {};
};

struct GeomBufOffsetRec {
    char tag[24] = {};
    uint32_t index = 0;
    uint64_t offset = 0;
    uint64_t length = 0;
};

struct GeomRuntimeCheckState {
    std::vector<GeomVertexLayoutRec> layouts;
    std::unordered_set<uint64_t> layoutHashes;
    std::vector<GeomBufOffsetRec> offsets;
    std::unordered_set<uint64_t> offsetHashes;
};

struct VVBufferProbeDump {
    bool activeThisFrame = false;
    bool hasP06V0 = false;
    uint64_t p06V0Offset = 0, p06V0Len = 0;
    size_t p06V0Count = 0;
    float p06V0[128] = {};
    bool hasP06V1 = false;
    uint64_t p06V1Offset = 0, p06V1Len = 0;
    size_t p06V1Count = 0;
    float p06V1[128] = {};
    bool hasP43F0 = false;
    uint64_t p43F0Offset = 0, p43F0Len = 0;
    size_t p43F0Count = 0;
    float p43F0[128] = {};
    uint8_t diagLoggedMask = 0;
    std::string diagNotes;
};

struct VVP71ActiveEnc {
    __weak id<MTLCommandBuffer> cmdBuf = nil;
    id<MTLTexture> colorTex = nil;
    uint32_t drawCount = 0;
};

struct RedirectedEncoderInfo {
    NSUInteger renderW = 0;
    NSUInteger renderH = 0;
    double scaleX = 1.0;
    double scaleY = 1.0;
};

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

enum class CaptureState : int {
    Idle = 0,
    Capturing = 1
};

// ---------------------------------------------------------------------------
// Lazy Heap-Allocated Singletons (ZERO non-trivial C++ global constructors)
// ---------------------------------------------------------------------------

std::mutex &swizzleMutex() { static auto *v = new std::mutex(); return *v; }
std::unordered_map<ClassSelKey, IMP, ClassSelHash> &origImps() {
    static auto *v = new std::unordered_map<ClassSelKey, IMP, ClassSelHash>();
    return *v;
}
std::unordered_set<uintptr_t> &swizzledDeviceClasses() { static auto *v = new std::unordered_set<uintptr_t>(); return *v; }
std::unordered_set<uintptr_t> &swizzledQueueClasses() { static auto *v = new std::unordered_set<uintptr_t>(); return *v; }
std::unordered_set<uintptr_t> &swizzledCmdBufClasses() { static auto *v = new std::unordered_set<uintptr_t>(); return *v; }
std::unordered_set<uintptr_t> &swizzledEncoderClasses() { static auto *v = new std::unordered_set<uintptr_t>(); return *v; }

std::mutex &renderMutex() { static auto *v = new std::mutex(); return *v; }
ActiveWorldFrame &worldFrame() { static auto *v = new ActiveWorldFrame(); return *v; }
LiveEnvTracker &envTracker() { static auto *v = new LiveEnvTracker(); return *v; }
std::unordered_map<uintptr_t, RedirectedEncoderInfo> &redirectedEncoders() {
    static auto *v = new std::unordered_map<uintptr_t, RedirectedEncoderInfo>();
    return *v;
}

std::mutex &captureMutex() { static auto *v = new std::mutex(); return *v; }
DeviceMetadata &deviceMeta() { static auto *v = new DeviceMetadata(); return *v; }
FrameDump &currentFrame() { static auto *v = new FrameDump(); return *v; }
std::unordered_map<uintptr_t, ActiveEncoderState> &activeEncoders() {
    static auto *v = new std::unordered_map<uintptr_t, ActiveEncoderState>();
    return *v;
}

std::atomic<bool> &isCapturingFrame() { static auto *v = new std::atomic<bool>(false); return *v; }
std::atomic<int> &captureState() { static auto *v = new std::atomic<int>(0); return *v; }
std::atomic<bool> &manualCaptureRequested() { static auto *v = new std::atomic<bool>(false); return *v; }
std::atomic<bool> &manualProbeRequested() { static auto *v = new std::atomic<bool>(false); return *v; }
std::atomic<const char *> &snapshotReasonAtomic() { static auto *v = new std::atomic<const char *>(nullptr); return *v; }
std::atomic<bool> &hasScaledEncoders() { static auto *v = new std::atomic<bool>(false); return *v; }
std::atomic<double> &drawableWidth() { static auto *v = new std::atomic<double>(0.0); return *v; }
std::atomic<double> &drawableHeight() { static auto *v = new std::atomic<double>(0.0); return *v; }
std::atomic<uintptr_t> &lastDrawableTexPtr() { static auto *v = new std::atomic<uintptr_t>(0); return *v; }

std::atomic<uint32_t> &frameCounter() { static auto *v = new std::atomic<uint32_t>(0); return *v; }
std::atomic<bool> &passGraphArmed() { static auto *v = new std::atomic<bool>(false); return *v; }
std::atomic<bool> &passGraphRecording() { static auto *v = new std::atomic<bool>(false); return *v; }
std::mutex &passGraphMutex() { static auto *v = new std::mutex(); return *v; }
std::vector<PassGraphEntry> &passGraphEntries() { static auto *v = new std::vector<PassGraphEntry>(); return *v; }
std::unordered_map<uintptr_t, size_t> &passGraphEncMap() { static auto *v = new std::unordered_map<uintptr_t, size_t>(); return *v; }
std::string &passGraphTag() { static auto *v = new std::string(); return *v; }

std::atomic<bool> &vvProbeArmed() { static auto *v = new std::atomic<bool>(false); return *v; }
std::atomic<bool> &vvProbeRecording() { static auto *v = new std::atomic<bool>(false); return *v; }
std::mutex &vvProbeMutex() { static auto *v = new std::mutex(); return *v; }
std::shared_ptr<VVProbeCaptureData> &vvProbeCurrentData() { static auto *v = new std::shared_ptr<VVProbeCaptureData>(); return *v; }
std::unordered_map<uintptr_t, VVProbeActiveEnc> &vvProbeEncMap() { static auto *v = new std::unordered_map<uintptr_t, VVProbeActiveEnc>(); return *v; }

std::mutex &vvLiveMutex() { static auto *v = new std::mutex(); return *v; }
VVLiveState &vvLiveState() { static auto *v = new VVLiveState(); return *v; }
std::atomic<uintptr_t> &vvP06EncoderPtr() { static auto *v = new std::atomic<uintptr_t>(0); return *v; }
std::atomic<uintptr_t> &vvP38EncoderPtr() { static auto *v = new std::atomic<uintptr_t>(0); return *v; }
std::atomic<bool> &vvLightingActive() { static auto *v = new std::atomic<bool>(false); return *v; }
std::atomic<bool> &vvBufDumpRequested() { static auto *v = new std::atomic<bool>(false); return *v; }
std::mutex &vvBufProbeMutex() { static auto *v = new std::mutex(); return *v; }
VVBufferProbeDump &vvBufProbeData() { static auto *v = new VVBufferProbeDump(); return *v; }
std::atomic<bool> &vvP71Armed() { static auto *v = new std::atomic<bool>(false); return *v; }
std::mutex &vvP71Mutex() { static auto *v = new std::mutex(); return *v; }
std::unordered_map<uintptr_t, VVP71ActiveEnc> &vvP71EncMap() {
    static auto *v = new std::unordered_map<uintptr_t, VVP71ActiveEnc>();
    return *v;
}
std::atomic<bool> &vvSkipArmed() { static auto *v = new std::atomic<bool>(false); return *v; }
std::mutex &vvSkipMutex() { static auto *v = new std::mutex(); return *v; }
std::unordered_set<uintptr_t> &vvSkippedDrawEncs() {
    static auto *v = new std::unordered_set<uintptr_t>();
    return *v;
}
std::atomic<bool> &geomCheckDone() { static auto *v = new std::atomic<bool>(false); return *v; }
std::mutex &geomCheckMutex() { static auto *v = new std::mutex(); return *v; }
GeomRuntimeCheckState &geomCheckState() { static auto *v = new GeomRuntimeCheckState(); return *v; }

// Trivially initialized globals ONLY.
static uint32_t g_vvActiveFrameCount = 0;
static bool g_vvProbeAutoArmed = false;
static bool g_vvBufDumpAutoDone = false;
static bool g_vvShadowViewFailLogged = false;
static uint32_t g_vvPresentCount = 0;
static bool g_cametalLayerSwizzled = false;
static bool g_finalizeOnNextEmptyEncoders = false;
static bool g_sessionDrawableLogged = false;
static uint64_t g_lastProbedCompileToken = 0;
static dispatch_queue_t g_ioQueue = nullptr;
static MRTXRenderResources *g_res = nil;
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
    if (!label.empty()) h = fnv1a64(label, h);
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
        case MTLPixelFormatR16Float: return @"R16Float";
        case MTLPixelFormatRG8Unorm: return @"RG8Unorm";
        case MTLPixelFormatRG16Float: return @"RG16Float";
        case MTLPixelFormatRGBA8Unorm: return @"RGBA8Unorm";
        case MTLPixelFormatRGBA8Unorm_sRGB: return @"RGBA8Unorm_sRGB";
        case MTLPixelFormatBGRA8Unorm: return @"BGRA8Unorm";
        case MTLPixelFormatBGRA8Unorm_sRGB: return @"BGRA8Unorm_sRGB";
        case MTLPixelFormatRGB10A2Unorm: return @"RGB10A2Unorm";
        case MTLPixelFormatRG11B10Float: return @"RG11B10Float";
        case MTLPixelFormatBGR10A2Unorm: return @"BGR10A2Unorm";
        case MTLPixelFormatRGBA16Float: return @"RGBA16Float";
        case MTLPixelFormatRGBA32Float: return @"RGBA32Float";
        case MTLPixelFormatDepth16Unorm: return @"Depth16Unorm";
        case MTLPixelFormatDepth32Float: return @"Depth32Float";
        case MTLPixelFormatStencil8: return @"Stencil8";
        case MTLPixelFormatDepth32Float_Stencil8: return @"Depth32Float_Stencil8";
        case 255: return @"Depth24Unorm_Stencil8";
        default: return [NSString stringWithFormat:@"MTLPixelFormat(%lu)", (unsigned long)fmt];
    }
}

bool isSRGBPixelFormat(MTLPixelFormat fmt) {
    return fmt == MTLPixelFormatBGRA8Unorm_sRGB ||
           fmt == MTLPixelFormatRGBA8Unorm_sRGB ||
           fmt == MTLPixelFormatR8Unorm_sRGB ||
           fmt == MTLPixelFormatRG8Unorm_sRGB;
}

// ---------------------------------------------------------------------------
// Error File Writer (fallback diagnostics on device)
// ---------------------------------------------------------------------------

void writeErrorLogAsync(NSString *message) {
    NSString *copy = [message copy] ?: @"Unknown error";
    NSLog(@"[MetalRTX] ERROR: %@", copy);
    MRTXFullReportError(@"runtime", copy);
    MRTXPackManagerLogDebug([NSString stringWithFormat:@"runtime_error %@", copy]);
    if (!g_ioQueue) return;
    dispatch_async(g_ioQueue, ^{
        @autoreleasepool {
            NSArray<NSString *> *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
            if (!docs.firstObject) return;
            NSString *path = [docs.firstObject stringByAppendingPathComponent:@"metalrtx_error.txt"];
            NSString *payload = [NSString stringWithFormat:@"[%@] %@\n", [NSDate date], copy];
            [payload writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
        }
    });
}

// One-time diagnostic logger for non-100% scale configurations (writes Documents/metalrtx_debug.txt).
std::unordered_set<uint64_t> &loggedScaleConfigs() {
    static auto *v = new std::unordered_set<uint64_t>();
    return *v;
}

void logScaleConfigOnce(NSUInteger drawableW,
                        NSUInteger drawableH,
                        NSUInteger scaledW,
                        NSUInteger scaledH,
                        MTLPixelFormat pixelFormat,
                        BOOL metalFXRequested,
                        BOOL metalFXActive) {
    uint64_t key = (static_cast<uint64_t>(drawableW) << 40) ^
                   (static_cast<uint64_t>(drawableH) << 24) ^
                   (static_cast<uint64_t>(scaledW) << 12) ^
                   static_cast<uint64_t>(scaledH) ^
                   (static_cast<uint64_t>(pixelFormat) << 2) ^
                   (metalFXRequested ? 2ULL : 0ULL) ^
                   (metalFXActive ? 1ULL : 0ULL);
    {
        std::lock_guard<std::mutex> lock(renderMutex());
        if (!loggedScaleConfigs().insert(key).second) return;
    }
    NSString *line = [NSString stringWithFormat:
        @"[%@] drawable=%lux%lu scaled=%lux%lu pixelFormat=%@ metalFXRequested=%d metalFXActive=%d\n",
        [NSDate date],
        (unsigned long)drawableW, (unsigned long)drawableH,
        (unsigned long)scaledW, (unsigned long)scaledH,
        pixelFormatName(pixelFormat),
        metalFXRequested ? 1 : 0,
        metalFXActive ? 1 : 0];
    NSLog(@"[MetalRTX] DEBUG: %@", line);
    if (!g_ioQueue) return;
    dispatch_async(g_ioQueue, ^{
        @autoreleasepool {
            NSArray<NSString *> *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
            if (!docs.firstObject) return;
            NSString *path = [docs.firstObject stringByAppendingPathComponent:@"metalrtx_debug.txt"];
            NSString *existing = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] ?: @"";
            NSString *combined = [existing stringByAppendingString:line];
            [combined writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
        }
    });
}

// ---------------------------------------------------------------------------
// Safe Objective-C Swizzle Helpers (noexcept + @try/@catch + try/catch)
// ---------------------------------------------------------------------------

IMP getOrigImp(id selfObj, SEL sel) noexcept {
    if (!selfObj || !sel) return nullptr;
    try {
        @try {
            Class cls = object_getClass(selfObj);
            uintptr_t selPtr = reinterpret_cast<uintptr_t>(sel);
            std::lock_guard<std::mutex> lock(swizzleMutex());
            auto &map = origImps();
            while (cls) {
                auto it = map.find(ClassSelKey{reinterpret_cast<uintptr_t>(cls), selPtr});
                if (it != map.end()) return it->second;
                cls = class_getSuperclass(cls);
            }
        } @catch (NSException *ex) {
            NSLog(@"[MetalRTX] getOrigImp exception: %@", ex);
        }
    } catch (...) {
        return nullptr;
    }
    return nullptr;
}

bool swizzleInstanceMethod(Class cls, SEL origSel, IMP newImp) noexcept {
    if (!cls || !origSel || !newImp) return false;
    try {
        @try {
            uintptr_t clsPtr = reinterpret_cast<uintptr_t>(cls);
            uintptr_t selPtr = reinterpret_cast<uintptr_t>(origSel);
            std::lock_guard<std::mutex> lock(swizzleMutex());
            auto &map = origImps();
            ClassSelKey key{clsPtr, selPtr};
            if (map.find(key) != map.end()) return false;

            Method origMethod = class_getInstanceMethod(cls, origSel);
            if (!origMethod) return false;
            const char *types = method_getTypeEncoding(origMethod);
            IMP origImp = method_getImplementation(origMethod);
            if (!types || !origImp) return false;

            Class superCls = class_getSuperclass(cls);
            Method superMethod = superCls ? class_getInstanceMethod(superCls, origSel) : nullptr;
            if (origMethod == superMethod) {
                class_addMethod(cls, origSel, origImp, types);
                origMethod = class_getInstanceMethod(cls, origSel);
                if (!origMethod) return false;
            }

            NSString *cleanSel = [[NSString stringWithUTF8String:sel_getName(origSel)]
                                  stringByReplacingOccurrencesOfString:@":" withString:@"_"];
            NSString *swzName = [NSString stringWithFormat:@"__mrx_swz_%@_%lx",
                                 cleanSel, static_cast<unsigned long>(clsPtr)];
            SEL swzSel = sel_registerName([swzName UTF8String]);
            if (!class_addMethod(cls, swzSel, newImp, types)) return false;
            Method swzMethod = class_getInstanceMethod(cls, swzSel);
            if (!swzMethod) return false;

            try {
                map[key] = origImp;
            } catch (...) {
                return false;
            }
            method_exchangeImplementations(origMethod, swzMethod);
            return true;
        } @catch (NSException *ex) {
            NSLog(@"[MetalRTX] swizzleInstanceMethod exception on %s: %@", sel_getName(origSel), ex);
        }
    } catch (...) {
        return false;
    }
    return false;
}

// ---------------------------------------------------------------------------
// MetalFX Runtime Capability Probe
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
    DeviceMetadata &meta = deviceMeta();
    if (meta.initialized) return;

    meta.initialized = true;
    meta.name = fromNSString(device.name);
    if ([device respondsToSelector:@selector(supportsFamily:)]) {
        meta.apple7 = [device supportsFamily:static_cast<MTLGPUFamily>(kGPUFamilyApple7)];
        meta.apple8 = [device supportsFamily:static_cast<MTLGPUFamily>(kGPUFamilyApple8)];
        meta.apple9 = [device supportsFamily:static_cast<MTLGPUFamily>(kGPUFamilyApple9)];
        meta.common3 = [device supportsFamily:static_cast<MTLGPUFamily>(kGPUFamilyCommon3)];
        meta.mac2 = [device supportsFamily:static_cast<MTLGPUFamily>(kGPUFamilyMac2)];
    }
    meta.metalFXSpatial = checkMetalFXScalerSupported(@"MTLFXSpatialScalerDescriptor", device);
    meta.metalFXTemporal = checkMetalFXScalerSupported(@"MTLFXTemporalScalerDescriptor", device);

    NSLog(@"[MetalRTX] Device: %s | Apple7=%d Apple8=%d Apple9=%d | MetalFX(Spatial=%d, Temporal=%d)",
          meta.name.c_str(), meta.apple7, meta.apple8, meta.apple9,
          meta.metalFXSpatial, meta.metalFXTemporal);
}

// ---------------------------------------------------------------------------
// Post-Process Pipeline Creation & MTLBinaryArchive Caching
// ---------------------------------------------------------------------------

NSURL *binaryArchiveCacheURL() {
    NSArray<NSString *> *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES);
    if (!caches.firstObject) return nil;
    return [NSURL fileURLWithPath:[caches.firstObject stringByAppendingPathComponent:@"metalrtx_cache.metallib"]];
}

id<MTLRenderPipelineState> buildFullscreenPSO(MRTXRenderResources *res,
                                              id<MTLFunction> vs,
                                              NSString *fsName,
                                              MTLPixelFormat colorFormat,
                                              NSString *label,
                                              BOOL *outAddedToArchive,
                                              NSError **outErr) {
    id<MTLFunction> fs = [res.shaderLibrary newFunctionWithName:fsName];
    if (!fs) {
        if (outErr) {
            *outErr = [NSError errorWithDomain:@"MetalRTX"
                                          code:100
                                      userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Missing fragment function: %@", fsName]}];
        }
        return nil;
    }

    MTLRenderPipelineDescriptor *pd = [[MTLRenderPipelineDescriptor alloc] init];
    pd.label = label;
    pd.vertexFunction = vs;
    pd.fragmentFunction = fs;
    pd.colorAttachments[0].pixelFormat = colorFormat;
    pd.colorAttachments[0].blendingEnabled = NO;

    if (res.binaryArchive) {
        pd.binaryArchives = @[res.binaryArchive];
    }

    NSError *err = nil;
    id<MTLRenderPipelineState> pso = [res.device newRenderPipelineStateWithDescriptor:pd error:&err];
    if (!pso) {
        if (outErr) *outErr = err;
        return nil;
    }

    if (res.binaryArchive && outAddedToArchive) {
        @try {
            NSError *archErr = nil;
            if ([res.binaryArchive addRenderPipelineFunctionsWithDescriptor:pd error:&archErr]) {
                *outAddedToArchive = YES;
            }
        } @catch (NSException *ex) {
            NSLog(@"[MetalRTX] BinaryArchive add exception: %@", ex);
        }
    }
    return pso;
}

BOOL ensurePostProcessPipelines(id<MTLDevice> device, MTLPixelFormat outputColorFormat) {
    if (!device) return NO;
    if (!g_res) {
        g_res = [[MRTXRenderResources alloc] init];
        g_res.device = device;
    }
    MRTXRenderResources *res = g_res;
    if (res.compileFailed) return NO;
    if (res.pipelinesReady && res.psoColorFormat == outputColorFormat) return YES;

    @try {
        if (!res.device) res.device = device;
        if (!res.spatialScalerChecked) {
            res.spatialScalerChecked = YES;
            res.spatialScalerSupported = checkMetalFXScalerSupported(@"MTLFXSpatialScalerDescriptor", device);
        }

        if (!res.linearSampler) {
            MTLSamplerDescriptor *sd = [[MTLSamplerDescriptor alloc] init];
            sd.minFilter = MTLSamplerMinMagFilterLinear;
            sd.magFilter = MTLSamplerMinMagFilterLinear;
            sd.mipFilter = MTLSamplerMipFilterNotMipmapped;
            sd.sAddressMode = MTLSamplerAddressModeClampToEdge;
            sd.tAddressMode = MTLSamplerAddressModeClampToEdge;
            res.linearSampler = [device newSamplerStateWithDescriptor:sd];
            sd.mipFilter = MTLSamplerMipFilterLinear;
            res.packMipLinear = [device newSamplerStateWithDescriptor:sd];
        }
        if (!res.nearestSampler) {
            MTLSamplerDescriptor *nsd = [[MTLSamplerDescriptor alloc] init];
            nsd.minFilter = MTLSamplerMinMagFilterNearest;
            nsd.magFilter = MTLSamplerMinMagFilterNearest;
            nsd.mipFilter = MTLSamplerMipFilterNotMipmapped;
            nsd.sAddressMode = MTLSamplerAddressModeClampToEdge;
            nsd.tAddressMode = MTLSamplerAddressModeClampToEdge;
            res.nearestSampler = [device newSamplerStateWithDescriptor:nsd];
            nsd.mipFilter = MTLSamplerMipFilterLinear;
            res.packMipNearest = [device newSamplerStateWithDescriptor:nsd];
        }

        NSURL *archiveURL = binaryArchiveCacheURL();
        if (!res.binaryArchive && archiveURL) {
            if (@available(iOS 14.0, *)) {
                MTLBinaryArchiveDescriptor *ad = [[MTLBinaryArchiveDescriptor alloc] init];
                if ([[NSFileManager defaultManager] fileExistsAtPath:archiveURL.path]) {
                    ad.url = archiveURL;
                }
                NSError *archErr = nil;
                res.binaryArchive = [device newBinaryArchiveWithDescriptor:ad error:&archErr];
                if (!res.binaryArchive && ad.url) {
                    // Corrupt/stale cache (e.g. OS update) -> clear and create fresh.
                    [[NSFileManager defaultManager] removeItemAtURL:archiveURL error:nil];
                    ad.url = nil;
                    res.binaryArchive = [device newBinaryArchiveWithDescriptor:ad error:&archErr];
                }
            }
        }

        if (!res.shaderLibrary) {
            NSString *mslSource = [NSString stringWithUTF8String:metalrtx::kPostProcessMSL];
            MTLCompileOptions *opts = [[MTLCompileOptions alloc] init];
            opts.fastMathEnabled = YES;
            NSError *libErr = nil;
            res.shaderLibrary = [device newLibraryWithSource:mslSource options:opts error:&libErr];
            if (!res.shaderLibrary) {
                res.compileFailed = YES;
                writeErrorLogAsync([NSString stringWithFormat:@"MSL library compile failed: %@", libErr.localizedDescription ?: @"unknown"]);
                return NO;
            }
            MRTXFullReportAppend(@"[STARTUP] kPostProcessMSL compile: OK\n");
        }

        id<MTLFunction> vs = [res.shaderLibrary newFunctionWithName:@"mrtx_fullscreen_vs"];
        if (!vs) {
            res.compileFailed = YES;
            writeErrorLogAsync(@"Missing vertex function: mrtx_fullscreen_vs");
            return NO;
        }

        BOOL addedToArchive = NO;
        NSError *psoErr = nil;
        if (!res.bloomExtractPSO) {
            res.bloomExtractPSO = buildFullscreenPSO(res, vs, @"mrtx_bloom_extract_fs", MTLPixelFormatRGBA16Float, @"MRTX_BloomExtract", &addedToArchive, &psoErr);
        }
        if (res.bloomExtractPSO && !res.kawaseDownPSO) {
            res.kawaseDownPSO = buildFullscreenPSO(res, vs, @"mrtx_kawase_down_fs", MTLPixelFormatRGBA16Float, @"MRTX_KawaseDown", &addedToArchive, &psoErr);
        }
        if (res.kawaseDownPSO && !res.kawaseUpPSO) {
            res.kawaseUpPSO = buildFullscreenPSO(res, vs, @"mrtx_kawase_up_fs", MTLPixelFormatRGBA16Float, @"MRTX_KawaseUp", &addedToArchive, &psoErr);
        }
        if (!res.shadowWhiteTex) {
            MTLTextureDescriptor *swd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
                                                                                           width:1
                                                                                          height:1
                                                                                       mipmapped:NO];
            swd.storageMode = MTLStorageModeShared;
            swd.usage = MTLTextureUsageShaderRead;
            id<MTLTexture> sw = [device newTextureWithDescriptor:swd];
            if (sw) {
                static const uint16_t kHalfOneRGBA[4] = {0x3C00, 0x3C00, 0x3C00, 0x3C00};
                [sw replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 withBytes:kHalfOneRGBA bytesPerRow:sizeof(kHalfOneRGBA)];
                sw.label = @"MRTX_ShadowWhite1x1";
                res.shadowWhiteTex = sw;
            }
        }
        if (!res.depthWhiteTex) {
            MTLTextureDescriptor *dwd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Float
                                                                                           width:1
                                                                                          height:1
                                                                                       mipmapped:NO];
            dwd.storageMode = MTLStorageModeShared;
            dwd.usage = MTLTextureUsageShaderRead;
            id<MTLTexture> dw = [device newTextureWithDescriptor:dwd];
            if (dw) {
                static const float kFloatOne = 1.0f;
                [dw replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 withBytes:&kFloatOne bytesPerRow:sizeof(kFloatOne)];
                dw.label = @"MRTX_DepthWhite1x1";
                res.depthWhiteTex = dw;
            }
        }
        if (!res.neutralNormalTex) {
            MTLTextureDescriptor *nnd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                           width:1
                                                                                          height:1
                                                                                       mipmapped:NO];
            nnd.storageMode = MTLStorageModeShared;
            nnd.usage = MTLTextureUsageShaderRead;
            id<MTLTexture> nn = [device newTextureWithDescriptor:nnd];
            if (nn) {
                static const uint8_t kFlatNormalRGBA[4] = {128, 128, 255, 255};
                [nn replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 withBytes:kFlatNormalRGBA bytesPerRow:sizeof(kFlatNormalRGBA)];
                nn.label = @"MRTX_NeutralNormal1x1";
                res.neutralNormalTex = nn;
            }
        }
        if (!res.neutralSpecularTex) {
            MTLTextureDescriptor *nsd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                           width:1
                                                                                          height:1
                                                                                       mipmapped:NO];
            nsd.storageMode = MTLStorageModeShared;
            nsd.usage = MTLTextureUsageShaderRead;
            id<MTLTexture> ns = [device newTextureWithDescriptor:nsd];
            if (ns) {
                static const uint8_t kZeroSpecRGBA[4] = {0, 0, 0, 0};
                [ns replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 withBytes:kZeroSpecRGBA bytesPerRow:sizeof(kZeroSpecRGBA)];
                ns.label = @"MRTX_NeutralSpecular1x1";
                res.neutralSpecularTex = ns;
            }
        }
        if (!res.vvMCEntityZeroTex) {
            MTLTextureDescriptor *mcd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Uint
                                                                                           width:1
                                                                                          height:1
                                                                                       mipmapped:NO];
            mcd.storageMode = MTLStorageModeShared;
            mcd.usage = MTLTextureUsageShaderRead;
            id<MTLTexture> mc = [device newTextureWithDescriptor:mcd];
            if (mc) {
                static const uint8_t kZeroEntity = 0;
                [mc replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 withBytes:&kZeroEntity bytesPerRow:sizeof(kZeroEntity)];
                mc.label = @"MRTX_VVMCEntityZero1x1";
                res.vvMCEntityZeroTex = mc;
            }
        }
        if (!res.noise256Tex) {
            const NSUInteger nSize = 256;
            MTLTextureDescriptor *nd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                          width:nSize
                                                                                         height:nSize
                                                                                      mipmapped:NO];
            nd.storageMode = MTLStorageModeShared;
            nd.usage = MTLTextureUsageShaderRead;
            id<MTLTexture> nt = [device newTextureWithDescriptor:nd];
            if (nt) {
                std::vector<uint8_t> pixels(nSize * nSize * 4);
                uint32_t rng = 0x9E3779B9u;
                for (size_t i = 0; i < pixels.size(); ++i) {
                    rng ^= (rng << 13);
                    rng ^= (rng >> 17);
                    rng ^= (rng << 5);
                    pixels[i] = static_cast<uint8_t>(rng & 0xFFu);
                }
                [nt replaceRegion:MTLRegionMake2D(0, 0, nSize, nSize)
                      mipmapLevel:0
                        withBytes:pixels.data()
                      bytesPerRow:nSize * 4];
                nt.label = @"MRTX_ProceduralNoise256";
                res.noise256Tex = nt;
            }
        }

        if (res.kawaseUpPSO && (!res.compositePSO || !res.quadCopyPSO || !res.rgba16fCopyPSO || !res.depthCopyPSO || !res.normalWaterPSO || !res.ssShadowPSO || res.psoColorFormat != outputColorFormat)) {
            res.compositePSO = buildFullscreenPSO(res, vs, @"mrtx_composite_fs", outputColorFormat, @"MRTX_Composite", &addedToArchive, &psoErr);
            res.quadCopyPSO = buildFullscreenPSO(res, vs, @"mrtx_copy_fs", outputColorFormat, @"MRTX_Copy", &addedToArchive, &psoErr);
            if (!res.vvDebugViewPSO || res.psoColorFormat != outputColorFormat) {
                NSError *dbgErr = nil;
                res.vvDebugViewPSO = buildFullscreenPSO(res, vs, @"mrtx_vv_debug_view_frag", outputColorFormat, @"MRTX_VVDebugView", &addedToArchive, &dbgErr);
                if (!res.vvDebugViewPSO) {
                    NSLog(@"[MetalRTX] mrtx_vv_debug_view_frag PSO error (Standard mode unaffected): %@", dbgErr.localizedDescription ?: @"unknown");
                }
            }
            if (!res.gbufDebugViewPSO || res.psoColorFormat != outputColorFormat) {
                NSError *gdbgErr = nil;
                res.gbufDebugViewPSO = buildFullscreenPSO(res, vs, @"mrtx_gbuf_debug_view_frag", outputColorFormat, @"MRTX_GBufDebugView", &addedToArchive, &gdbgErr);
                if (!res.gbufDebugViewPSO) {
                    NSLog(@"[MetalRTX] mrtx_gbuf_debug_view_frag PSO error: %@", gdbgErr.localizedDescription ?: @"unknown");
                }
            }
            if (!res.rgba16fCopyPSO) {
                res.rgba16fCopyPSO = buildFullscreenPSO(res, vs, @"mrtx_copy_fs", MTLPixelFormatRGBA16Float, @"MRTX_CopyRGBA16F", &addedToArchive, &psoErr);
            }
            res.depthCopyPSO = buildFullscreenPSO(res, vs, @"mrtx_depth_copy_fs", MTLPixelFormatR32Float, @"MRTX_DepthCopy", &addedToArchive, &psoErr);
            res.normalWaterPSO = buildFullscreenPSO(res, vs, @"mrtx_gbuf_normal_water_fs", MTLPixelFormatRGBA16Float, @"MRTX_GbufNormalWater", &addedToArchive, &psoErr);
            if (!res.ssShadowPSO) {
                res.ssShadowPSO = buildFullscreenPSO(res, vs, @"mrtx_synth_shadow_frag", MTLPixelFormatRGBA16Float, @"MRTX_SSShadow", &addedToArchive, &psoErr);
            }
            if (!res.planBDepthMergePSO) {
                id<MTLFunction> dmFs = [res.shaderLibrary newFunctionWithName:@"mrtx_planb_depth_hw_merge_fs"];
                if (dmFs) {
                    MTLRenderPipelineDescriptor *dpd = [[MTLRenderPipelineDescriptor alloc] init];
                    dpd.label = @"MRTX_PlanBDepthMerge";
                    dpd.vertexFunction = vs;
                    dpd.fragmentFunction = dmFs;
                    dpd.colorAttachments[0].pixelFormat = MTLPixelFormatInvalid;
                    dpd.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
                    NSError *dmErr = nil;
                    res.planBDepthMergePSO = [res.device newRenderPipelineStateWithDescriptor:dpd error:&dmErr];
                    if (!res.planBDepthMergePSO) {
                        NSLog(@"[MetalRTX] PlanBDepthMerge PSO failed: %@", dmErr.localizedDescription ?: @"unknown");
                    }
                }
            }
            if (!res.planBDepthWriteState) {
                MTLDepthStencilDescriptor *dsd = [[MTLDepthStencilDescriptor alloc] init];
                dsd.depthCompareFunction = MTLCompareFunctionLessEqual;
                dsd.depthWriteEnabled = YES;
                res.planBDepthWriteState = [res.device newDepthStencilStateWithDescriptor:dsd];
            }
            if (!res.planBDepthReadOnlyState) {
                MTLDepthStencilDescriptor *dsd = [[MTLDepthStencilDescriptor alloc] init];
                dsd.depthCompareFunction = MTLCompareFunctionLessEqual;
                dsd.depthWriteEnabled = NO;
                res.planBDepthReadOnlyState = [res.device newDepthStencilStateWithDescriptor:dsd];
            }
            if (!res.planBDepthMergeState) {
                MTLDepthStencilDescriptor *dsd = [[MTLDepthStencilDescriptor alloc] init];
                dsd.depthCompareFunction = MTLCompareFunctionAlways;
                dsd.depthWriteEnabled = YES;
                res.planBDepthMergeState = [res.device newDepthStencilStateWithDescriptor:dsd];
            }
            if (!res.vvGbufBridgePSO) {
                id<MTLFunction> vvFs = [res.shaderLibrary newFunctionWithName:@"mrtx_vv_gbuffer_bridge_frag"];
                if (vvFs) {
                    MTLRenderPipelineDescriptor *vpd = [[MTLRenderPipelineDescriptor alloc] init];
                    vpd.label = @"MRTX_VVGBufferBridge";
                    vpd.vertexFunction = vs;
                    vpd.fragmentFunction = vvFs;
                    for (NSUInteger i = 0; i < 4; ++i) {
                        vpd.colorAttachments[i].pixelFormat = MTLPixelFormatRGBA16Float;
                        vpd.colorAttachments[i].blendingEnabled = NO;
                    }
                    NSError *vvErr = nil;
                    res.vvGbufBridgePSO = [res.device newRenderPipelineStateWithDescriptor:vpd error:&vvErr];
                    if (!res.vvGbufBridgePSO) {
                        NSLog(@"[MetalRTX] mrtx_vv_gbuffer_bridge_frag PSO error (Standard mode unaffected): %@", vvErr.localizedDescription ?: @"unknown");
                    }
                }
            }
            res.psoColorFormat = outputColorFormat;
        }

        if (!res.daylightPSO && res.shaderLibrary) {
            id<MTLFunction> fn = [res.shaderLibrary newFunctionWithName:@"mrtx_planb_daylight"];
            if (fn) res.daylightPSO = [device newComputePipelineStateWithFunction:fn error:nil];
        }
        if (!res.probePSO && res.shaderLibrary) {
            id<MTLFunction> probeFn = [res.shaderLibrary newFunctionWithName:@"mrtx_probe_cs"];
            if (probeFn) {
                NSError *cpErr = nil;
                res.probePSO = [device newComputePipelineStateWithFunction:probeFn error:&cpErr];
                if (!res.probePSO) {
                    NSLog(@"[MetalRTX] mrtx_probe_cs PSO error: %@", cpErr.localizedDescription ?: @"unknown");
                }
            }
        }
        if (!res.depthProbePSO && res.shaderLibrary) {
            id<MTLFunction> dpFn = [res.shaderLibrary newFunctionWithName:@"mrtx_depth_probe_cs"];
            if (dpFn) {
                res.depthProbePSO = [device newComputePipelineStateWithFunction:dpFn error:nil];
            }
        }
        if (!res.texDepthProbePSO && res.shaderLibrary) {
            id<MTLFunction> tdpFn = [res.shaderLibrary newFunctionWithName:@"mrtx_tex_depth_probe_cs"];
            if (tdpFn) {
                res.texDepthProbePSO = [device newComputePipelineStateWithFunction:tdpFn error:nil];
            }
        }
        if (!res.vvExpPSO && res.shaderLibrary) {
            id<MTLFunction> expFn = [res.shaderLibrary newFunctionWithName:@"mrtx_vv_exposure_cs"];
            if (expFn) {
                res.vvExpPSO = [device newComputePipelineStateWithFunction:expFn error:nil];
            }
        }
        if (!res.vvExpReadbackBuf && device) {
            res.vvExpReadbackBuf = [device newBufferWithLength:sizeof(float) * 8 options:MTLResourceStorageModeShared];
            if (res.vvExpReadbackBuf && res.vvExpReadbackBuf.contents) {
                std::memset(res.vvExpReadbackBuf.contents, 0, sizeof(float) * 8);
            }
        }

        if (!res.bloomExtractPSO || !res.kawaseDownPSO || !res.kawaseUpPSO || !res.compositePSO ||
            !res.quadCopyPSO || !res.rgba16fCopyPSO || !res.depthCopyPSO || !res.normalWaterPSO || !res.ssShadowPSO) {
            res.compileFailed = YES;
            writeErrorLogAsync([NSString stringWithFormat:@"Pipeline creation failed: %@", psoErr.localizedDescription ?: @"unknown"]);
            return NO;
        }

        if (!res.materialProbePSO) {
            id<MTLFunction> material = [res.shaderLibrary newFunctionWithName:@"mrtx_planb_material_probe"];
            if (material) res.materialProbePSO = [device newComputePipelineStateWithFunction:material error:nil];
        }
        res.pipelinesReady = YES;
        MRTXFullReportAppend([NSString stringWithFormat:
            @"[STARTUP] Core PSOs (fmt=%@): bloomExtract=%@ kawaseDown=%@ kawaseUp=%@ composite=%@ copy=%@ rgba16fCopy=%@ depthCopy=%@ normalWater=%@ ssShadow=%@ synthGBuf=%@ planBDepthMerge=%@ vvBridge=%@ vvDebug=%@ gbufDebug=%@ probe=%@ depthProbe=%@ texDepthProbe=%@ metalFXScaler=%@\n",
            pixelFormatName(outputColorFormat),
            res.bloomExtractPSO ? @"OK" : @"NIL",
            res.kawaseDownPSO ? @"OK" : @"NIL",
            res.kawaseUpPSO ? @"OK" : @"NIL",
            res.compositePSO ? @"OK" : @"NIL",
            res.quadCopyPSO ? @"OK" : @"NIL",
            res.rgba16fCopyPSO ? @"OK" : @"NIL",
            res.depthCopyPSO ? @"OK" : @"NIL",
            res.normalWaterPSO ? @"OK" : @"NIL",
            res.ssShadowPSO ? @"OK" : @"NIL",
            res.synthGBufferPSO ? @"OK" : @"on-demand",
            res.planBDepthMergePSO ? @"OK" : @"NIL",
            res.vvGbufBridgePSO ? @"OK" : @"NIL",
            res.vvDebugViewPSO ? @"OK" : @"NIL",
            res.gbufDebugViewPSO ? @"OK" : @"NIL",
            res.probePSO ? @"OK" : @"NIL",
            res.depthProbePSO ? @"OK" : @"NIL",
            res.texDepthProbePSO ? @"OK" : @"NIL",
            res.spatialScaler ? @"OK" : @"pending-targets"]);

        if (addedToArchive && res.binaryArchive && archiveURL && g_ioQueue) {
            id<MTLBinaryArchive> arch = res.binaryArchive;
            dispatch_async(g_ioQueue, ^{
                @try {
                    NSError *saveErr = nil;
                    [arch serializeToURL:archiveURL error:&saveErr];
                } @catch (NSException *ex) {
                    NSLog(@"[MetalRTX] BinaryArchive serialize exception: %@", ex);
                }
            });
        }
        return YES;
    } @catch (NSException *ex) {
        res.compileFailed = YES;
        writeErrorLogAsync([NSString stringWithFormat:@"Pipeline init exception: %@", ex]);
        return NO;
    }
}

id<MTLTexture> makePrivateTexture(id<MTLDevice> device,
                                  NSUInteger w,
                                  NSUInteger h,
                                  MTLPixelFormat fmt,
                                  MTLTextureUsage usage,
                                  NSString *label) {
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:fmt
                                                                                  width:std::max<NSUInteger>(w, 1)
                                                                                 height:std::max<NSUInteger>(h, 1)
                                                                              mipmapped:NO];
    td.storageMode = MTLStorageModePrivate;
    // Strict TBDR rule: no unneeded ShaderWrite or pixel format views so Apple lossless compression stays active.
    td.usage = usage;
    id<MTLTexture> tex = [device newTextureWithDescriptor:td];
    tex.label = label;
    return tex;
}

BOOL ensureOffscreenTextures(id<MTLDevice> device,
                             NSUInteger renderW,
                             NSUInteger renderH,
                             NSUInteger fullW,
                             NSUInteger fullH,
                             MTLPixelFormat colorFormat,
                             MTLPixelFormat depthFormat,
                             BOOL needMetalFX,
                             BOOL standardPass = NO) {
    MRTXRenderResources *res = g_res;
    if (!res || !device) return NO;

    BOOL needRebuild =
        !res.worldColor || !res.worldDepth ||
        !res.bloomA || !res.bloomB || !res.bloomC ||
        res.renderW != renderW || res.renderH != renderH ||
        res.fullW != fullW || res.fullH != fullH ||
        res.worldColorFormat != colorFormat || res.worldDepthFormat != depthFormat;

    if (needRebuild) {
        MTLTextureUsage rtRead = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        // Match drawable pixelFormat (BGRA8Unorm on A16) so MCPE's immutable PSOs never fail validation.
        res.worldColor = makePrivateTexture(device, renderW, renderH, colorFormat, rtRead, @"MRTX_WorldColor");
        res.worldDepth = makePrivateTexture(device, renderW, renderH, depthFormat, rtRead, @"MRTX_WorldDepth");
        res.opaqueDepthTex = makePrivateTexture(device, renderW, renderH, MTLPixelFormatR32Float, rtRead, @"MRTX_OpaqueDepth");
        res.planBDepthTex = makePrivateTexture(device, renderW, renderH, MTLPixelFormatDepth32Float, rtRead, @"MRTX_PlanBDepth");
        res.planBSyncedDepthTex = makePrivateTexture(device, renderW, renderH, MTLPixelFormatDepth32Float, rtRead, @"MRTX_PlanBSyncedDepth");
        res.gbufNormalWaterTex = makePrivateTexture(device, renderW, renderH, MTLPixelFormatRGBA16Float, rtRead, @"MRTX_GbufNormalWater");

        NSUInteger hw = std::max<NSUInteger>(renderW / 2, 1);
        NSUInteger hh = std::max<NSUInteger>(renderH / 2, 1);
        NSUInteger qw = std::max<NSUInteger>(renderW / 4, 1);
        NSUInteger qh = std::max<NSUInteger>(renderH / 4, 1);
        NSUInteger ew = std::max<NSUInteger>(renderW / 8, 1);
        NSUInteger eh = std::max<NSUInteger>(renderH / 8, 1);

        res.ssShadowTex = makePrivateTexture(device, hw, hh, MTLPixelFormatRGBA16Float, rtRead, @"MRTX_SSShadowHalf");
        res.synthDiscardTex = makePrivateTexture(device, renderW, renderH, MTLPixelFormatRGBA16Float, rtRead, @"MRTX_SynthDiscard");
        res.extraSynthSinks = [NSMutableArray array];
        res.bloomA = makePrivateTexture(device, hw, hh, MTLPixelFormatRGBA16Float, rtRead, @"MRTX_BloomHalf");
        res.bloomB = makePrivateTexture(device, qw, qh, MTLPixelFormatRGBA16Float, rtRead, @"MRTX_BloomQuarter");
        res.bloomC = makePrivateTexture(device, ew, eh, MTLPixelFormatRGBA16Float, rtRead, @"MRTX_BloomEighth");

        res.renderW = renderW;
        res.renderH = renderH;
        res.fullW = fullW;
        res.fullH = fullH;
        res.worldColorFormat = colorFormat;
        res.worldDepthFormat = depthFormat;
        res.postOut = nil;
        res.upscaleOut = nil;
        res.spatialScaler = nil;

        NSLog(@"[MetalRTX] Allocated offscreen TBDR targets: world=%lux%lu (%@), full=%lux%lu",
              (unsigned long)renderW, (unsigned long)renderH, pixelFormatName(colorFormat),
              (unsigned long)fullW, (unsigned long)fullH);
    }

    NSString *fxResult = nil;
    if (standardPass && !needMetalFX) {
        fxResult = (renderW == fullW && renderH == fullH) ? @"native-resolution" : @"disabled";
    } else if (standardPass && !res.spatialScalerSupported) {
        Class cls = NSClassFromString(@"MTLFXSpatialScalerDescriptor");
        fxResult = !cls ? @"descriptor-class-unavailable"
            : (![cls respondsToSelector:NSSelectorFromString(@"supportsDevice:")]
                ? @"supportsDevice-unavailable" : @"supportsDevice-returned-NO");
    }
    if (needMetalFX && res.spatialScalerSupported) {
#if MRTX_HAS_METALFX_HEADERS
        if (@available(iOS 16.0, *)) {
            if (!res.spatialScaler || !res.postOut ||
                res.scalerInputW != renderW || res.scalerInputH != renderH ||
                res.scalerOutputW != fullW || res.scalerOutputH != fullH ||
                res.scalerFormat != colorFormat) {
                @try {
                    MTLFXSpatialScalerDescriptor *sd = [[MTLFXSpatialScalerDescriptor alloc] init];
                    sd.inputWidth = renderW;
                    sd.inputHeight = renderH;
                    sd.outputWidth = fullW;
                    sd.outputHeight = fullH;
                    sd.colorTextureFormat = colorFormat;
                    sd.outputTextureFormat = colorFormat;
                    sd.colorProcessingMode = MTLFXSpatialScalerColorProcessingModePerceptual;
                    id<MTLFXSpatialScaler> scaler = [sd newSpatialScalerWithDevice:device];
                    res.spatialScaler = scaler;
                    res.scalerInputW = renderW;
                    res.scalerInputH = renderH;
                    res.scalerOutputW = fullW;
                    res.scalerOutputH = fullH;
                    res.scalerFormat = colorFormat;
                    if (scaler) {
                        MTLTextureUsage inUsage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | scaler.colorTextureUsage;
                        res.postOut = makePrivateTexture(device, renderW, renderH, colorFormat, inUsage, @"MRTX_PostOut");
                        if (!res.postOut) fxResult = @"input-texture-allocation-failed";
                        if (standardPass && res.postOut) {
                            MTLTextureUsage usage = scaler.outputTextureUsage | MTLTextureUsageShaderRead;
                            res.upscaleOut = makePrivateTexture(device, fullW, fullH, colorFormat, usage, @"MRTX_UpscaleOut");
                            if (!res.upscaleOut) {
                                fxResult = @"output-texture-allocation-failed";
                                res.spatialScaler = nil;
                                res.postOut = nil;
                            }
                        }
                        NSLog(@"[MetalRTX] Created MTLFXSpatialScaler %lux%lu -> %lux%lu",
                              (unsigned long)renderW, (unsigned long)renderH,
                              (unsigned long)fullW, (unsigned long)fullH);
                    } else {
                        fxResult = sd ? @"newSpatialScalerWithDevice-returned-nil" : @"descriptor-allocation-failed";
                    }
                } @catch (NSException *ex) {
                    fxResult = [NSString stringWithFormat:@"%@ %@", ex.name, ex.reason];
                    NSLog(@"[MetalRTX] MetalFX scaler creation failed, falling back to linear composite: %@", ex);
                    res.spatialScaler = nil;
                    res.postOut = nil;
                }
            }
        } else {
            fxResult = @"requires-iOS16";
        }
#else
        fxResult = @"built-without-MetalFX-headers";
#endif
    }

    if (standardPass) {
        NSString *status = fxResult ?: @"ready";
        if (needRebuild || ![res.planBScalerStatus isEqualToString:status]) {
            res.planBScalerStatus = status;
            MRTXFullReportAppend([NSString stringWithFormat:
                @"[PLANB_METALFX] metalFXScaler=%@ result=%@ device=%@ requested=%d supported=%d input=%lux%lu output=%lux%lu format=%@ (%lu) mode=perceptual\n",
                fxResult ? @"inactive" : @"OK", status, device.name, needMetalFX ? 1 : 0,
                res.spatialScalerSupported ? 1 : 0, (unsigned long)renderW, (unsigned long)renderH,
                (unsigned long)fullW, (unsigned long)fullH, pixelFormatName(colorFormat), (unsigned long)colorFormat]);
        }
    }

    return (res.worldColor && res.worldDepth && res.opaqueDepthTex && res.gbufNormalWaterTex &&
            res.bloomA && res.bloomB && res.bloomC);
}

// ---------------------------------------------------------------------------
// Execute Post-Process & Optional MetalFX Spatial Upscale (before Pass 11)
// ---------------------------------------------------------------------------

static inline NSString *shortFmtName(MTLPixelFormat fmt) {
    switch (fmt) {
        case MTLPixelFormatRGBA16Float: return @"RGBA16F";
        case MTLPixelFormatBGRA8Unorm:  return @"BGRA8";
        case MTLPixelFormatBGRA8Unorm_sRGB: return @"BGRA8_sRGB";
        case MTLPixelFormatRGBA8Unorm:  return @"RGBA8";
        case MTLPixelFormatR32Float:    return @"R32F";
        case MTLPixelFormatDepth32Float_Stencil8: return @"D32F_S8";
        case MTLPixelFormatDepth32Float: return @"D32F";
        default: return pixelFormatName(fmt);
    }
}

static constexpr size_t kMaxPassGraphEntries = 128;

void captureAttachment(AttachmentSnapshot &out, MTLRenderPassAttachmentDescriptor *att, int32_t index);

static void recordInternalPassForFrameDump(MTLRenderPassDescriptor *rpd,
                                           NSString *label,
                                           uint32_t fixedDraws) {
    if (!rpd) return;
    std::lock_guard<std::mutex> lock(captureMutex());
    FrameDump &cur = currentFrame();
    if (captureState().load(std::memory_order_relaxed) != static_cast<int>(CaptureState::Capturing) ||
        cur.passes.size() >= kMaxPassesPerFrame) {
        return;
    }
    PassSnapshot pass;
    pass.passIndex = static_cast<uint32_t>(cur.passes.size());
    pass.commandBufferLabel = "MRTX";
    pass.encoderLabel = fromNSString(label);
    pass.totalDrawCalls = fixedDraws;
    for (NSUInteger i = 0; i < 8; ++i) {
        MTLRenderPassColorAttachmentDescriptor *ca = rpd.colorAttachments[i];
        if (ca && ca.texture) {
            AttachmentSnapshot snap;
            captureAttachment(snap, ca, static_cast<int32_t>(i));
            pass.colorAttachments.push_back(std::move(snap));
        }
    }
    if (rpd.depthAttachment && rpd.depthAttachment.texture) {
        pass.hasDepth = true;
        captureAttachment(pass.depthAttachment, rpd.depthAttachment, -1);
    }
    if (rpd.stencilAttachment && rpd.stencilAttachment.texture) {
        pass.hasStencil = true;
        captureAttachment(pass.stencilAttachment, rpd.stencilAttachment, -1);
    }
    cur.totalDrawCalls += fixedDraws;
    cur.passes.push_back(std::move(pass));
}

static void recordPassGraphDescriptor(MTLRenderPassDescriptor *rpd,
                                      NSString *label,
                                      id<MTLRenderCommandEncoder> enc,
                                      bool isInternal,
                                      uint32_t fixedDraws) {
    if (isInternal && rpd && isCapturingFrame().load(std::memory_order_acquire)) {
        recordInternalPassForFrameDump(rpd, label, fixedDraws);
    }
    if (!passGraphRecording().load(std::memory_order_relaxed) || !rpd) return;
    std::lock_guard<std::mutex> lock(passGraphMutex());
    auto &entries = passGraphEntries();
    if (entries.size() >= kMaxPassGraphEntries) return;

    PassGraphEntry entry;
    entry.passIndex = static_cast<uint32_t>(entries.size());
    entry.label = fromNSString(label ?: (enc ? enc.label : nil));
    entry.isInternal = isInternal;
    entry.drawCount = fixedDraws;

    NSMutableArray<NSString *> *cParts = [NSMutableArray array];
    for (NSUInteger i = 0; i < 8; ++i) {
        MTLRenderPassColorAttachmentDescriptor *ca = rpd.colorAttachments[i];
        if (!ca || !ca.texture) continue;
        entry.colorCount++;
        [cParts addObject:[NSString stringWithFormat:@"c%lu:%@ %lux%lu L:%@ S:%@",
                           (unsigned long)i,
                           shortFmtName(ca.texture.pixelFormat),
                           (unsigned long)ca.texture.width,
                           (unsigned long)ca.texture.height,
                           loadActionName(ca.loadAction),
                           storeActionName(ca.storeAction)]];
    }
    entry.colorDesc = fromNSString([cParts componentsJoinedByString:@","]);

    MTLRenderPassDepthAttachmentDescriptor *da = rpd.depthAttachment;
    if (da && da.texture) {
        entry.hasDepth = true;
        NSString *dStr = [NSString stringWithFormat:@"%@ %lux%lu L:%@ S:%@",
                          shortFmtName(da.texture.pixelFormat),
                          (unsigned long)da.texture.width,
                          (unsigned long)da.texture.height,
                          loadActionName(da.loadAction),
                          storeActionName(da.storeAction)];
        entry.depthDesc = fromNSString(dStr);
    }

    size_t idx = entries.size();
    entries.push_back(std::move(entry));
    if (!isInternal && enc) {
        passGraphEncMap()[reinterpret_cast<uintptr_t>((__bridge void *)enc)] = idx;
    }
}

static inline void recordPassGraphDraw(id enc) {
    if (!passGraphRecording().load(std::memory_order_relaxed)) return;
    std::lock_guard<std::mutex> lock(passGraphMutex());
    auto &map = passGraphEncMap();
    auto it = map.find(reinterpret_cast<uintptr_t>((__bridge void *)enc));
    if (it != map.end()) {
        auto &entries = passGraphEntries();
        if (it->second < entries.size()) {
            entries[it->second].drawCount++;
        }
    }
}

static inline void closePassGraphEncoder(id enc) {
    if (!passGraphRecording().load(std::memory_order_relaxed)) return;
    std::lock_guard<std::mutex> lock(passGraphMutex());
    auto &map = passGraphEncMap();
    auto it = map.find(reinterpret_cast<uintptr_t>((__bridge void *)enc));
    if (it != map.end()) {
        auto &entries = passGraphEntries();
        if (it->second < entries.size() && entries[it->second].label.empty()) {
            NSString *lbl = [(id<MTLRenderCommandEncoder>)enc label];
            if (lbl) entries[it->second].label = fromNSString(lbl);
        }
        map.erase(it);
    }
}

static void flushOrArmPassGraphOnPresent() {
    if (passGraphRecording().load(std::memory_order_acquire)) {
        std::vector<PassGraphEntry> snapshot;
        std::string tag;
        {
            std::lock_guard<std::mutex> lock(passGraphMutex());
            snapshot.swap(passGraphEntries());
            passGraphEncMap().clear();
            tag = passGraphTag();
            passGraphRecording().store(false, std::memory_order_release);
        }
        if (!snapshot.empty() && g_ioQueue) {
            dispatch_async(g_ioQueue, ^{
                @autoreleasepool {
                    NSMutableString *msg = [NSMutableString stringWithFormat:
                        @"\n[PASS_GRAPH %s] totalPasses=%lu\n",
                        tag.empty() ? "frame" : tag.c_str(),
                        (unsigned long)snapshot.size()];
                    for (const PassGraphEntry &e : snapshot) {
                        [msg appendFormat:@"  P%02u [%s] label=%s colors=%u(%s) depth=%s draws=%u\n",
                                          e.passIndex,
                                          e.isInternal ? "MRTX" : "MCPE",
                                          e.label.empty() ? "-" : e.label.c_str(),
                                          e.colorCount,
                                          e.colorDesc.empty() ? "none" : e.colorDesc.c_str(),
                                          e.hasDepth ? e.depthDesc.c_str() : "none",
                                          e.drawCount];
                    }
                    MRTXSessionLogAppend(msg);
                }
            });
        }
        return;
    }
    if (passGraphArmed().exchange(false, std::memory_order_acq_rel)) {
        std::lock_guard<std::mutex> lock(passGraphMutex());
        passGraphEntries().clear();
        passGraphEncMap().clear();
        passGraphRecording().store(true, std::memory_order_release);
    }
}

// ---------------------------------------------------------------------------
// Read-Only 1-Frame [VV_GBUF_PROBE] (strictly diagnostic; zero Vibrant Visuals
// dependency — only active during first-frame probe or manual Dump Frame).
// ---------------------------------------------------------------------------

static constexpr uint32_t kVVGridX = 16;
static constexpr uint32_t kVVGridY = 12;
static constexpr uint32_t kVVSamples = kVVGridX * kVVGridY; // 192
static constexpr NSUInteger kVVStride = 16;                 // 16B per sample slot

static inline float vvHalfToFloat(uint16_t h) {
    uint32_t sign = (static_cast<uint32_t>(h & 0x8000u)) << 16;
    uint32_t exp  = (h >> 10) & 0x1Fu;
    uint32_t mant = h & 0x03FFu;
    uint32_t bits = 0;
    if (exp == 0) {
        if (mant == 0) {
            bits = sign;
        } else {
            exp = 1;
            while ((mant & 0x0400u) == 0) { mant <<= 1; exp--; }
            mant &= 0x03FFu;
            bits = sign | ((exp + 112u) << 23) | (mant << 13);
        }
    } else if (exp == 31u) {
        bits = sign | 0x7F800000u | (mant << 13);
    } else {
        bits = sign | ((exp + 112u) << 23) | (mant << 13);
    }
    float f = 0.0f;
    std::memcpy(&f, &bits, sizeof(f));
    return f;
}

static inline bool vvStoreReadable(MTLStoreAction sa) {
    return (sa == MTLStoreActionStore || sa == MTLStoreActionStoreAndMultisampleResolve);
}

// Blits 16x12 individual 1x1 pixels into a tiny 3 KB MTLStorageModeShared staging buffer
// (NEVER targets a CAMetalDrawable; safely skips Memoryless/non-stored textures).
static id<MTLBuffer> vvSampleTexture16x12ToBuffer(id<MTLCommandBuffer> cmdBuf,
                                                  id<MTLTexture> tex,
                                                  MTLStoreAction storeAct,
                                                  MTLBlitOption blitOpts,
                                                  NSString *slotLabel,
                                                  std::string &noteOut) {
    if (!cmdBuf || !tex || tex.width == 0 || tex.height == 0) {
        noteOut += fromNSString(slotLabel) + "=nil ";
        return nil;
    }
    if (tex.storageMode == MTLStorageModeMemoryless) {
        noteOut += fromNSString(slotLabel) + "=Memoryless ";
        return nil;
    }
    if (!vvStoreReadable(storeAct)) {
        noteOut += fromNSString([NSString stringWithFormat:@"%@=Store:%@ ", slotLabel, storeActionName(storeAct)]);
        return nil;
    }
    id<MTLBuffer> buf = [cmdBuf.device newBufferWithLength:(kVVSamples * kVVStride)
                                                   options:MTLResourceStorageModeShared];
    if (!buf) {
        noteOut += fromNSString(slotLabel) + "=allocFail ";
        return nil;
    }
    std::memset(buf.contents, 0, kVVSamples * kVVStride);
    id<MTLBlitCommandEncoder> blit = [cmdBuf blitCommandEncoder];
    if (!blit) {
        noteOut += fromNSString(slotLabel) + "=blitNil ";
        return nil;
    }
    blit.label = [NSString stringWithFormat:@"MRTX_VVProbe_%@", slotLabel];
    const NSUInteger w = tex.width;
    const NSUInteger h = tex.height;
    for (uint32_t iy = 0; iy < kVVGridY; ++iy) {
        NSUInteger sy = std::min<NSUInteger>(static_cast<NSUInteger>(((iy + 0.5) / kVVGridY) * h), h - 1);
        for (uint32_t ix = 0; ix < kVVGridX; ++ix) {
            NSUInteger sx = std::min<NSUInteger>(static_cast<NSUInteger>(((ix + 0.5) / kVVGridX) * w), w - 1);
            NSUInteger dstOff = (static_cast<NSUInteger>(iy) * kVVGridX + ix) * kVVStride;
            [blit copyFromTexture:tex
                      sourceSlice:0
                      sourceLevel:0
                     sourceOrigin:MTLOriginMake(sx, sy, 0)
                       sourceSize:MTLSizeMake(1, 1, 1)
                         toBuffer:buf
                destinationOffset:dstOff
           destinationBytesPerRow:kVVStride
         destinationBytesPerImage:kVVStride
                          options:blitOpts];
        }
    }
    [blit endEncoding];
    return buf;
}

static void vvEmitProbeReportAsync(std::shared_ptr<VVProbeCaptureData> data) {
    if (!data || !g_ioQueue) return;
    dispatch_async(g_ioQueue, ^{
        @autoreleasepool {
            if (!data->hasOpaque && !data->hasShadow0 && !data->hasPostWater) {
                MRTXSessionLogAppend(@"[VV_GBUF_PROBE] mode=Standard (no deferred G-Buffer)");
                return;
            }
            NSMutableString *out = [NSMutableString stringWithFormat:
                @"\n[VV_GBUF_PROBE %s] opaque=%d(%lux%lu,draws=%u) shadow0=%d(%lux%lu,draws=%u) postWater=%d(%lux%lu,draws=%u)\n",
                data->tag.empty() ? "frame" : data->tag.c_str(),
                data->hasOpaque ? 1 : 0, (unsigned long)data->opaqueW, (unsigned long)data->opaqueH, data->opaqueDraws,
                data->hasShadow0 ? 1 : 0, (unsigned long)data->shadowW, (unsigned long)data->shadowH, data->shadowDraws,
                data->hasPostWater ? 1 : 0, (unsigned long)data->postWaterW, (unsigned long)data->postWaterH, data->postWaterDraws];
            if (!data->opaqueNote.empty()) [out appendFormat:@"  opaqueNote: %s\n", data->opaqueNote.c_str()];
            if (!data->shadowNote.empty()) [out appendFormat:@"  shadowNote: %s\n", data->shadowNote.c_str()];
            if (!data->postWaterNote.empty()) [out appendFormat:@"  postWaterNote: %s\n", data->postWaterNote.c_str()];

            // Determine sky mask from opaqueDepthBuf (supports both standard-Z sky=1 and reversed-Z sky=0).
            bool isSky[kVVSamples] = {};
            bool reversedZ = false;
            float opD[kVVSamples] = {};
            bool haveOpD = (data->opaqueDepthBuf && data->opaqueDepthBuf.contents);
            if (haveOpD) {
                const uint8_t *base = static_cast<const uint8_t *>(data->opaqueDepthBuf.contents);
                float minD = 1e30f, maxD = -1e30f, sumD = 0.0f;
                int lowCnt = 0, highCnt = 0;
                for (uint32_t i = 0; i < kVVSamples; ++i) {
                    float d = *reinterpret_cast<const float *>(base + i * kVVStride);
                    opD[i] = d;
                    if (std::isfinite(d)) {
                        minD = std::min(minD, d);
                        maxD = std::max(maxD, d);
                        sumD += d;
                        if (d <= 0.0005f) lowCnt++;
                        if (d >= 0.9995f) highCnt++;
                    }
                }
                reversedZ = (lowCnt > highCnt && maxD < 0.9995f);
                int skyCnt = 0, terrCnt = 0;
                for (uint32_t i = 0; i < kVVSamples; ++i) {
                    isSky[i] = reversedZ ? (opD[i] <= 0.0005f) : (opD[i] >= 0.9995f);
                    if (isSky[i]) skyCnt++; else terrCnt++;
                }
                [out appendFormat:@"  VV_OpaqueDepth (D32F_S8 %s): min=%.5f max=%.5f avg=%.5f sky=%.1f%% terr=%.1f%%\n",
                                  reversedZ ? "revZ" : "stdZ", minD, maxD, sumD / kVVSamples,
                                  100.0f * skyCnt / kVVSamples, 100.0f * terrCnt / kVVSamples];
            }
            if (data->postWaterDepthBuf && data->postWaterDepthBuf.contents) {
                const uint8_t *base = static_cast<const uint8_t *>(data->postWaterDepthBuf.contents);
                float minD = 1e30f, maxD = -1e30f, sumD = 0.0f;
                int skyCnt = 0, terrCnt = 0, diffCnt = 0;
                for (uint32_t i = 0; i < kVVSamples; ++i) {
                    float d = *reinterpret_cast<const float *>(base + i * kVVStride);
                    if (std::isfinite(d)) {
                        minD = std::min(minD, d);
                        maxD = std::max(maxD, d);
                        sumD += d;
                        if (reversedZ ? (d <= 0.0005f) : (d >= 0.9995f)) skyCnt++; else terrCnt++;
                        if (haveOpD && std::fabs(d - opD[i]) > 1e-6f) diffCnt++;
                    }
                }
                [out appendFormat:@"  VV_PostWaterDepth (D32F_S8): min=%.5f max=%.5f avg=%.5f sky=%.1f%% terr=%.1f%% diffFromOpaque=%.1f%%\n",
                                  minD, maxD, sumD / kVVSamples,
                                  100.0f * skyCnt / kVVSamples, 100.0f * terrCnt / kVVSamples,
                                  100.0f * diffCnt / kVVSamples];
            }
            if (data->opaqueC0Buf && data->opaqueC0Buf.contents) {
                const uint8_t *base = static_cast<const uint8_t *>(data->opaqueC0Buf.contents);
                uint32_t mn[4] = {0xFFFF, 0xFFFF, 0xFFFF, 0xFFFF}, mx[4] = {0, 0, 0, 0};
                double sum[4] = {0, 0, 0, 0};
                NSMutableArray<NSString *> *skySamp = [NSMutableArray array];
                NSMutableArray<NSString *> *terrSamp = [NSMutableArray array];
                for (uint32_t i = 0; i < kVVSamples; ++i) {
                    const uint16_t *p = reinterpret_cast<const uint16_t *>(base + i * kVVStride);
                    for (int c = 0; c < 4; ++c) {
                        mn[c] = std::min<uint32_t>(mn[c], p[c]);
                        mx[c] = std::max<uint32_t>(mx[c], p[c]);
                        sum[c] += p[c];
                    }
                    if (isSky[i] && skySamp.count < 4) {
                        [skySamp addObject:[NSString stringWithFormat:@"(0x%04X,0x%04X,0x%04X,0x%04X)", p[0], p[1], p[2], p[3]]];
                    } else if (!isSky[i] && terrSamp.count < 4) {
                        [terrSamp addObject:[NSString stringWithFormat:@"(0x%04X,0x%04X,0x%04X,0x%04X)", p[0], p[1], p[2], p[3]]];
                    }
                }
                [out appendFormat:@"  VV_Gbuf_C0 (RGBA16Uint): min=(0x%04X,0x%04X,0x%04X,0x%04X) max=(0x%04X,0x%04X,0x%04X,0x%04X) avg=(%.1f,%.1f,%.1f,%.1f)\n"
                                  @"    sky=[%@] terr=[%@]\n",
                                  mn[0], mn[1], mn[2], mn[3], mx[0], mx[1], mx[2], mx[3],
                                  sum[0] / kVVSamples, sum[1] / kVVSamples, sum[2] / kVVSamples, sum[3] / kVVSamples,
                                  [skySamp componentsJoinedByString:@" "], [terrSamp componentsJoinedByString:@" "]];

                // One-shot C0 histogram across sky, lit terrain, shaded terrain, and water.
                const uint8_t *c1Base = (data->opaqueC1Buf && data->opaqueC1Buf.contents)
                    ? static_cast<const uint8_t *>(data->opaqueC1Buf.contents) : nullptr;
                const uint8_t *pwBase = (data->postWaterDepthBuf && data->postWaterDepthBuf.contents)
                    ? static_cast<const uint8_t *>(data->postWaterDepthBuf.contents) : nullptr;
                std::unordered_map<uint64_t, uint32_t> histSky, histLit, histShade, histWater;
                auto packC0 = [](const uint16_t *p) -> uint64_t {
                    return (uint64_t(p[0]) << 48) | (uint64_t(p[1]) << 32) | (uint64_t(p[2]) << 16) | uint64_t(p[3]);
                };
                for (uint32_t i = 0; i < kVVSamples; ++i) {
                    const uint16_t *p = reinterpret_cast<const uint16_t *>(base + i * kVVStride);
                    uint64_t key = packC0(p);
                    bool waterPx = false;
                    if (haveOpD && pwBase && !isSky[i]) {
                        float pw = *reinterpret_cast<const float *>(pwBase + i * kVVStride);
                        if (std::isfinite(pw) && std::fabs(pw - opD[i]) > 1e-6f) waterPx = true;
                    }
                    if (isSky[i]) {
                        histSky[key]++;
                    } else if (waterPx) {
                        histWater[key]++;
                    } else {
                        float lum = 0.5f;
                        if (c1Base) {
                            const uint8_t *c1 = c1Base + i * kVVStride;
                            lum = (0.2126f * c1[0] + 0.7152f * c1[1] + 0.0722f * c1[2]) / 255.0f;
                        }
                        if (lum >= 0.45f) histLit[key]++;
                        else histShade[key]++;
                    }
                }
                auto fmtHist = [](const std::unordered_map<uint64_t, uint32_t> &h) -> NSString * {
                    if (h.empty()) return @"none";
                    std::vector<std::pair<uint64_t, uint32_t>> vec(h.begin(), h.end());
                    std::sort(vec.begin(), vec.end(), [](const auto &a, const auto &b) { return a.second > b.second; });
                    NSMutableArray<NSString *> *parts = [NSMutableArray array];
                    size_t limit = std::min<size_t>(vec.size(), 6);
                    for (size_t k = 0; k < limit; ++k) {
                        uint64_t v = vec[k].first;
                        [parts addObject:[NSString stringWithFormat:@"(0x%04X,0x%04X,0x%04X,0x%04X)x%u",
                                          (unsigned)((v >> 48) & 0xFFFFu), (unsigned)((v >> 32) & 0xFFFFu),
                                          (unsigned)((v >> 16) & 0xFFFFu), (unsigned)(v & 0xFFFFu),
                                          vec[k].second]];
                    }
                    return [parts componentsJoinedByString:@" "];
                };
                [out appendFormat:@"  VV_Gbuf_C0_Hist: sky=%@\n    litTerr=%@\n    shadedTerr=%@\n    water=%@\n",
                                  fmtHist(histSky), fmtHist(histLit), fmtHist(histShade), fmtHist(histWater)];
            }
            if (data->opaqueC1Buf && data->opaqueC1Buf.contents) {
                const uint8_t *base = static_cast<const uint8_t *>(data->opaqueC1Buf.contents);
                float sMin[4] = {2, 2, 2, 2}, sMax[4] = {-1, -1, -1, -1}, sSum[4] = {0, 0, 0, 0}; int sCnt = 0;
                float tMin[4] = {2, 2, 2, 2}, tMax[4] = {-1, -1, -1, -1}, tSum[4] = {0, 0, 0, 0}; int tCnt = 0;
                NSMutableArray<NSString *> *sSamp = [NSMutableArray array];
                NSMutableArray<NSString *> *tSamp = [NSMutableArray array];
                for (uint32_t i = 0; i < kVVSamples; ++i) {
                    const uint8_t *p = base + i * kVVStride;
                    float v[4] = {p[0] / 255.0f, p[1] / 255.0f, p[2] / 255.0f, p[3] / 255.0f};
                    if (isSky[i]) {
                        for (int c = 0; c < 4; ++c) { sMin[c] = std::min(sMin[c], v[c]); sMax[c] = std::max(sMax[c], v[c]); sSum[c] += v[c]; }
                        sCnt++;
                        if (sSamp.count < 4) [sSamp addObject:[NSString stringWithFormat:@"(%.3f,%.3f,%.3f,%.3f)", v[0], v[1], v[2], v[3]]];
                    } else {
                        for (int c = 0; c < 4; ++c) { tMin[c] = std::min(tMin[c], v[c]); tMax[c] = std::max(tMax[c], v[c]); tSum[c] += v[c]; }
                        tCnt++;
                        if (tSamp.count < 4) [tSamp addObject:[NSString stringWithFormat:@"(%.3f,%.3f,%.3f,%.3f)", v[0], v[1], v[2], v[3]]];
                    }
                }
                float sd = std::max(sCnt, 1), td = std::max(tCnt, 1);
                [out appendFormat:@"  VV_Gbuf_C1 (RGBA8Unorm): skyAvg=(%.3f,%.3f,%.3f,%.3f) min=(%.3f,%.3f,%.3f,%.3f) max=(%.3f,%.3f,%.3f,%.3f) samples=[%@]\n"
                                  @"    terrAvg=(%.3f,%.3f,%.3f,%.3f) min=(%.3f,%.3f,%.3f,%.3f) max=(%.3f,%.3f,%.3f,%.3f) samples=[%@]\n",
                                  sSum[0]/sd, sSum[1]/sd, sSum[2]/sd, sSum[3]/sd,
                                  sCnt?sMin[0]:0, sCnt?sMin[1]:0, sCnt?sMin[2]:0, sCnt?sMin[3]:0,
                                  sCnt?sMax[0]:0, sCnt?sMax[1]:0, sCnt?sMax[2]:0, sCnt?sMax[3]:0,
                                  [sSamp componentsJoinedByString:@" "],
                                  tSum[0]/td, tSum[1]/td, tSum[2]/td, tSum[3]/td,
                                  tCnt?tMin[0]:0, tCnt?tMin[1]:0, tCnt?tMin[2]:0, tCnt?tMin[3]:0,
                                  tCnt?tMax[0]:0, tCnt?tMax[1]:0, tCnt?tMax[2]:0, tCnt?tMax[3]:0,
                                  [tSamp componentsJoinedByString:@" "]];
            }
            if (data->opaqueC2Buf && data->opaqueC2Buf.contents) {
                const uint8_t *base = static_cast<const uint8_t *>(data->opaqueC2Buf.contents);
                float sMin[4] = {1e30f, 1e30f, 1e30f, 1e30f}, sMax[4] = {-1e30f, -1e30f, -1e30f, -1e30f}, sSum[4] = {0, 0, 0, 0}; int sCnt = 0;
                float tMin[4] = {1e30f, 1e30f, 1e30f, 1e30f}, tMax[4] = {-1e30f, -1e30f, -1e30f, -1e30f}, tSum[4] = {0, 0, 0, 0}; int tCnt = 0;
                NSMutableArray<NSString *> *sSamp = [NSMutableArray array];
                NSMutableArray<NSString *> *tSamp = [NSMutableArray array];
                for (uint32_t i = 0; i < kVVSamples; ++i) {
                    const uint16_t *p = reinterpret_cast<const uint16_t *>(base + i * kVVStride);
                    float v[4] = {vvHalfToFloat(p[0]), vvHalfToFloat(p[1]), vvHalfToFloat(p[2]), vvHalfToFloat(p[3])};
                    if (!std::isfinite(v[0]) || !std::isfinite(v[1]) || !std::isfinite(v[2]) || !std::isfinite(v[3])) continue;
                    if (isSky[i]) {
                        for (int c = 0; c < 4; ++c) { sMin[c] = std::min(sMin[c], v[c]); sMax[c] = std::max(sMax[c], v[c]); sSum[c] += v[c]; }
                        sCnt++;
                        if (sSamp.count < 4) [sSamp addObject:[NSString stringWithFormat:@"(%.3f,%.3f,%.3f,%.3f)", v[0], v[1], v[2], v[3]]];
                    } else {
                        for (int c = 0; c < 4; ++c) { tMin[c] = std::min(tMin[c], v[c]); tMax[c] = std::max(tMax[c], v[c]); tSum[c] += v[c]; }
                        tCnt++;
                        if (tSamp.count < 4) [tSamp addObject:[NSString stringWithFormat:@"(%.3f,%.3f,%.3f,%.3f)", v[0], v[1], v[2], v[3]]];
                    }
                }
                float sd = std::max(sCnt, 1), td = std::max(tCnt, 1);
                [out appendFormat:@"  VV_Gbuf_C2 (RGBA16Float): skyAvg=(%.3f,%.3f,%.3f,%.3f) min=(%.3f,%.3f,%.3f,%.3f) max=(%.3f,%.3f,%.3f,%.3f) samples=[%@]\n"
                                  @"    terrAvg=(%.3f,%.3f,%.3f,%.3f) min=(%.3f,%.3f,%.3f,%.3f) max=(%.3f,%.3f,%.3f,%.3f) samples=[%@]\n",
                                  sSum[0]/sd, sSum[1]/sd, sSum[2]/sd, sSum[3]/sd,
                                  sCnt?sMin[0]:0, sCnt?sMin[1]:0, sCnt?sMin[2]:0, sCnt?sMin[3]:0,
                                  sCnt?sMax[0]:0, sCnt?sMax[1]:0, sCnt?sMax[2]:0, sCnt?sMax[3]:0,
                                  [sSamp componentsJoinedByString:@" "],
                                  tSum[0]/td, tSum[1]/td, tSum[2]/td, tSum[3]/td,
                                  tCnt?tMin[0]:0, tCnt?tMin[1]:0, tCnt?tMin[2]:0, tCnt?tMin[3]:0,
                                  tCnt?tMax[0]:0, tCnt?tMax[1]:0, tCnt?tMax[2]:0, tCnt?tMax[3]:0,
                                  [tSamp componentsJoinedByString:@" "]];
            }
            if (data->shadow0Buf && data->shadow0Buf.contents) {
                const uint8_t *base = static_cast<const uint8_t *>(data->shadow0Buf.contents);
                float minD = 1e30f, maxD = -1e30f, sumD = 0.0f;
                int casterCnt = 0, validCnt = 0;
                for (uint32_t i = 0; i < kVVSamples; ++i) {
                    float d = *reinterpret_cast<const float *>(base + i * kVVStride);
                    if (std::isfinite(d)) {
                        minD = std::min(minD, d);
                        maxD = std::max(maxD, d);
                        sumD += d;
                        if (d < 0.999999f) casterCnt++;
                        validCnt++;
                    }
                }
                float vd = std::max(validCnt, 1);
                [out appendFormat:@"  VV_ShadowCascade0 (2048x2048 Depth32Float): min=%.5f max=%.5f avg=%.5f casters=%.1f%%\n",
                                  validCnt ? minD : 0.0f, validCnt ? maxD : 0.0f, sumD / vd,
                                  100.0f * casterCnt / vd];
            }
            if (data->hasP38FragBuf0) {
                [out appendFormat:@"  VV_P38_FragBuf0 (offset=%llu len=%llu first 64 floats):\n",
                                  (unsigned long long)data->p38BufOffset,
                                  (unsigned long long)data->p38BufLength];
                for (int row = 0; row < 16; ++row) {
                    const float *f = &data->p38FragBuf0[row * 4];
                    [out appendFormat:@"    [%02d..%02d] %.4f %.4f %.4f %.4f\n",
                                      row * 4, row * 4 + 3, f[0], f[1], f[2], f[3]];
                }
            }
            MRTXSessionLogAppend(out);
        }
    });
}

static void vvProbeMaybeFlushLocked(const std::shared_ptr<VVProbeCaptureData> &data) {
    if (data && data->frameFinished && data->pendingCmdBufs == 0 && !data->flushed) {
        data->flushed = true;
        vvEmitProbeReportAsync(data);
    }
}

static void vvProbeRegisterEncoder(id<MTLCommandBuffer> cmdBuf,
                                   MTLRenderPassDescriptor *rpd,
                                   id<MTLRenderCommandEncoder> enc) {
    if (!vvProbeRecording().load(std::memory_order_relaxed) || !cmdBuf || !rpd || !enc) return;
    NSUInteger cCount = 0;
    for (NSUInteger i = 0; i < 8; ++i) {
        MTLRenderPassColorAttachmentDescriptor *ca = rpd.colorAttachments[i];
        if (ca && ca.texture) cCount++;
    }
    MTLRenderPassColorAttachmentDescriptor *ca0 = rpd.colorAttachments[0];
    MTLRenderPassColorAttachmentDescriptor *ca1 = rpd.colorAttachments[1];
    MTLRenderPassColorAttachmentDescriptor *ca2 = rpd.colorAttachments[2];
    MTLRenderPassDepthAttachmentDescriptor *da = rpd.depthAttachment;
    if (!da || !da.texture) return;

    const bool isGbufSig =
        (cCount == 3 && ca0 && ca0.texture && ca1 && ca1.texture && ca2 && ca2.texture &&
         ca0.texture.pixelFormat == MTLPixelFormatRGBA16Uint &&
         ca1.texture.pixelFormat == MTLPixelFormatRGBA8Unorm &&
         ca2.texture.pixelFormat == MTLPixelFormatRGBA16Float &&
         da.texture.pixelFormat == MTLPixelFormatDepth32Float_Stencil8);
    const bool isShadow0Sig =
        (cCount == 0 && da.texture.pixelFormat == MTLPixelFormatDepth32Float &&
         da.texture.width == 2048 && da.texture.height == 2048);
    if (!isGbufSig && !isShadow0Sig) return;

    VVProbeActiveEnc entry;
    entry.cmdBuf = cmdBuf;
    entry.colorCount = cCount;
    entry.dFmt = da.texture.pixelFormat;
    entry.dStore = da.storeAction;
    entry.dW = da.texture.width;
    entry.dH = da.texture.height;
    entry.depth = da.texture;
    if (isGbufSig) {
        entry.c0 = ca0.texture; entry.c0Fmt = ca0.texture.pixelFormat; entry.c0Store = ca0.storeAction;
        entry.c1 = ca1.texture; entry.c1Fmt = ca1.texture.pixelFormat; entry.c1Store = ca1.storeAction;
        entry.c2 = ca2.texture; entry.c2Fmt = ca2.texture.pixelFormat; entry.c2Store = ca2.storeAction;
        entry.cW = ca0.texture.width; entry.cH = ca0.texture.height;
    }
    std::lock_guard<std::mutex> lock(vvProbeMutex());
    vvProbeEncMap()[reinterpret_cast<uintptr_t>((__bridge void *)enc)] = std::move(entry);
}

static inline void vvProbeRecordDraw(id enc) {
    if (!vvProbeRecording().load(std::memory_order_relaxed)) return;
    std::lock_guard<std::mutex> lock(vvProbeMutex());
    auto &map = vvProbeEncMap();
    auto it = map.find(reinterpret_cast<uintptr_t>((__bridge void *)enc));
    if (it != map.end()) it->second.drawCount++;
}

static void vvProbeOnEndEncoding(id enc) {
    if (!vvProbeRecording().load(std::memory_order_relaxed)) return;
    VVProbeActiveEnc entry;
    std::shared_ptr<VVProbeCaptureData> data;
    bool captureOpaque = false;
    bool captureShadow0 = false;
    bool capturePostWater = false;
    {
        std::lock_guard<std::mutex> lock(vvProbeMutex());
        auto &map = vvProbeEncMap();
        auto it = map.find(reinterpret_cast<uintptr_t>((__bridge void *)enc));
        if (it == map.end()) return;
        entry = std::move(it->second);
        map.erase(it);
        data = vvProbeCurrentData();
        if (!data || entry.drawCount < 10) return;

        const bool isGbufSig = (entry.colorCount == 3 && entry.c0 && entry.c1 && entry.c2 && entry.depth);
        const bool isShadow0Sig = (entry.colorCount == 0 && entry.depth && entry.dFmt == MTLPixelFormatDepth32Float &&
                                   entry.dW == 2048 && entry.dH == 2048);
        if (isShadow0Sig && !data->hasShadow0) {
            data->hasShadow0 = true;
            data->seenShadow0 = true;
            data->shadowW = entry.dW; data->shadowH = entry.dH; data->shadowDraws = entry.drawCount;
            captureShadow0 = true;
        } else if (isGbufSig && !data->seenShadow0 && !data->hasOpaque) {
            data->hasOpaque = true;
            data->opaqueW = entry.cW; data->opaqueH = entry.cH; data->opaqueDraws = entry.drawCount;
            captureOpaque = true;
        } else if (isGbufSig && data->seenShadow0 && !data->hasPostWater) {
            data->hasPostWater = true;
            data->postWaterW = entry.cW; data->postWaterH = entry.cH; data->postWaterDraws = entry.drawCount;
            capturePostWater = true;
        } else {
            return;
        }
    }

    id<MTLCommandBuffer> cmdBuf = entry.cmdBuf;
    if (!cmdBuf || !data) return;

    std::string note;
    if (captureOpaque) {
        data->opaqueC0Buf = vvSampleTexture16x12ToBuffer(cmdBuf, entry.c0, entry.c0Store, MTLBlitOptionNone, @"opaqueC0", note);
        data->opaqueC1Buf = vvSampleTexture16x12ToBuffer(cmdBuf, entry.c1, entry.c1Store, MTLBlitOptionNone, @"opaqueC1", note);
        data->opaqueC2Buf = vvSampleTexture16x12ToBuffer(cmdBuf, entry.c2, entry.c2Store, MTLBlitOptionNone, @"opaqueC2", note);
        data->opaqueDepthBuf = vvSampleTexture16x12ToBuffer(cmdBuf, entry.depth, entry.dStore, MTLBlitOptionDepthFromDepthStencil, @"opaqueDepth", note);
        if (!note.empty()) { std::lock_guard<std::mutex> lock(vvProbeMutex()); data->opaqueNote = note; }
    } else if (captureShadow0) {
        data->shadow0Buf = vvSampleTexture16x12ToBuffer(cmdBuf, entry.depth, entry.dStore, MTLBlitOptionNone, @"shadow0", note);
        if (!note.empty()) { std::lock_guard<std::mutex> lock(vvProbeMutex()); data->shadowNote = note; }
    } else if (capturePostWater) {
        data->postWaterDepthBuf = vvSampleTexture16x12ToBuffer(cmdBuf, entry.depth, entry.dStore, MTLBlitOptionDepthFromDepthStencil, @"postWaterDepth", note);
        if (!note.empty()) { std::lock_guard<std::mutex> lock(vvProbeMutex()); data->postWaterNote = note; }
    }

    bool needHandler = false;
    uintptr_t cbKey = reinterpret_cast<uintptr_t>((__bridge const void *)cmdBuf);
    {
        std::lock_guard<std::mutex> lock(vvProbeMutex());
        if (data->attachedCmdBufs.insert(cbKey).second) {
            data->pendingCmdBufs++;
            needHandler = true;
        }
    }
    if (needHandler) {
        std::shared_ptr<VVProbeCaptureData> captured = data;
        [cmdBuf addCompletedHandler:^(id<MTLCommandBuffer> _cb) {
            (void)_cb;
            std::lock_guard<std::mutex> lock(vvProbeMutex());
            if (captured->pendingCmdBufs > 0) captured->pendingCmdBufs--;
            vvProbeMaybeFlushLocked(captured);
        }];
    }
}

static void flushOrArmVVProbeOnPresent() {
    if (!g_vvProbeAutoArmed) {
        if (++g_vvPresentCount >= 120) {
            g_vvProbeAutoArmed = true;
            vvProbeArmed().store(true, std::memory_order_release);
        }
    }
    if (vvProbeRecording().load(std::memory_order_acquire)) {
        std::lock_guard<std::mutex> lock(vvProbeMutex());
        vvProbeEncMap().clear();
        vvProbeRecording().store(false, std::memory_order_release);
        auto data = vvProbeCurrentData();
        vvProbeCurrentData().reset();
        if (data) {
            data->frameFinished = true;
            vvProbeMaybeFlushLocked(data);
        }
        return;
    }
    if (vvProbeArmed().exchange(false, std::memory_order_acq_rel)) {
        std::lock_guard<std::mutex> lock(vvProbeMutex());
        vvProbeEncMap().clear();
        auto fresh = std::make_shared<VVProbeCaptureData>();
        fresh->tag = "frame";
        vvProbeCurrentData() = fresh;
        vvProbeRecording().store(true, std::memory_order_release);
    }
}

bool encodeFullscreenPass(id<MTLCommandBuffer> cmdBuf,
                          id<MTLTexture> target,
                          id<MTLRenderPipelineState> pso,
                          id<MTLTexture> tex0,
                          id<MTLTexture> tex1,
                          id<MTLTexture> tex2,
                          id<MTLSamplerState> sampler,
                          id<MTLSamplerState> depthSampler,
                          const metalrtx::PostProcessUniforms &u,
                          NSString *label) {
    if (!cmdBuf || !target || !pso) return false;
    MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
    rpd.colorAttachments[0].texture = target;
    rpd.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    rpd.colorAttachments[0].storeAction = MTLStoreActionStore;

    // Call the ORIGINAL unswizzled renderCommandEncoderWithDescriptor: directly
    // so our own internal passes never trigger recursion or interception!
    SEL encSel = @selector(renderCommandEncoderWithDescriptor:);
    IMP origEncImp = getOrigImp(cmdBuf, encSel);
    if (!origEncImp) return false;
    id<MTLRenderCommandEncoder> enc =
        reinterpret_cast<id<MTLRenderCommandEncoder> (*)(id, SEL, MTLRenderPassDescriptor *)>(origEncImp)(cmdBuf, encSel, rpd);
    if (!enc) return false;

    enc.label = label;
    [enc setRenderPipelineState:pso];
    if (tex0) [enc setFragmentTexture:tex0 atIndex:0];
    if (tex1) [enc setFragmentTexture:tex1 atIndex:1];
    if (tex2) [enc setFragmentTexture:tex2 atIndex:2];
    if (sampler) [enc setFragmentSamplerState:sampler atIndex:0];
    if (depthSampler) [enc setFragmentSamplerState:depthSampler atIndex:1];
    [enc setFragmentBytes:&u length:sizeof(u) atIndex:0];
    [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [enc endEncoding];
    recordPassGraphDescriptor(rpd, label, nil, true, 1);
    return true;
}

void encodeOpaqueDepthSnapshot(id<MTLCommandBuffer> cmdBuf) {
    MRTXRenderResources *res = g_res;
    if (!cmdBuf || !res || !res.depthCopyPSO || !res.worldDepth || !res.opaqueDepthTex) return;
    metalrtx::PostProcessUniforms dummy{};
    encodeFullscreenPass(cmdBuf, res.opaqueDepthTex, res.depthCopyPSO,
                         res.worldDepth, nil, nil,
                         res.linearSampler, res.nearestSampler, dummy, @"MRTX_OpaqueDepthSnapshot");
}

void encodeGbufNormalWater(id<MTLCommandBuffer> cmdBuf, const ActiveWorldFrame &frame) {
    MRTXRenderResources *res = g_res;
    if (!cmdBuf || !res || !res.normalWaterPSO || !res.worldDepth || !res.opaqueDepthTex || !res.gbufNormalWaterTex) return;
    metalrtx::PostProcessUniforms u{};
    u.texelSizeX = 1.0f / static_cast<float>(std::max<NSUInteger>(res.worldDepth.width, 1));
    u.texelSizeY = 1.0f / static_cast<float>(std::max<NSUInteger>(res.worldDepth.height, 1));
    u.isDepthReversed = frame.isDepthReversed ? 1.0f : 0.0f;
    u.nearPlane = 0.025f;
    u.farPlane = 512.0f;
    encodeFullscreenPass(cmdBuf, res.gbufNormalWaterTex, res.normalWaterPSO,
                         res.worldDepth, res.opaqueDepthTex, nil,
                         res.linearSampler, res.nearestSampler, u, @"MRTX_GbufNormalWater");
}

void encodeSynthShadow(id<MTLCommandBuffer> cmdBuf,
                       const metalrtx::MRTXSynthGBufferUniforms &su) {
    MRTXRenderResources *res = g_res;
    if (!cmdBuf || !res || !res.ssShadowPSO || !res.worldDepth || !res.ssShadowTex) return;
    MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
    rpd.colorAttachments[0].texture = res.ssShadowTex;
    rpd.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    rpd.colorAttachments[0].storeAction = MTLStoreActionStore;

    SEL encSel = @selector(renderCommandEncoderWithDescriptor:);
    IMP origEncImp = getOrigImp(cmdBuf, encSel);
    if (!origEncImp) return;
    id<MTLRenderCommandEncoder> enc =
        reinterpret_cast<id<MTLRenderCommandEncoder> (*)(id, SEL, MTLRenderPassDescriptor *)>(origEncImp)(cmdBuf, encSel, rpd);
    if (!enc) return;

    enc.label = @"MRTX_SSShadowPass";
    [enc setRenderPipelineState:res.ssShadowPSO];
    [enc setFragmentTexture:res.worldDepth atIndex:0];
    [enc setFragmentTexture:(res.noise256Tex ?: res.shadowWhiteTex) atIndex:1];
    if (res.nearestSampler) [enc setFragmentSamplerState:res.nearestSampler atIndex:1];
    [enc setFragmentBytes:&su length:sizeof(su) atIndex:0];
    [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [enc endEncoding];
    recordPassGraphDescriptor(rpd, @"MRTX_SSShadowPass", nil, true, 1);
}

static uint64_t planBMRTKey(id<MTLTexture> __strong const *targets) {
    return planb::mrtKey(targets[0].pixelFormat, targets[1].pixelFormat,
                          targets[2].pixelFormat, targets[3].pixelFormat);
}

static void planBSetMRTFormats(MTLRenderPipelineDescriptor *pd, id<MTLTexture> __strong const *targets) {
    for (NSUInteger i = 0; i < 4; ++i) {
        pd.colorAttachments[i].pixelFormat = targets[i].pixelFormat;
        pd.colorAttachments[i].blendingEnabled = NO;
    }
}

static BOOL planBResolveTargets(MRTXRenderResources *res, id<MTLTexture> __strong *targets) {
    if (!targets[0] || !res.synthDiscardTex) return NO;
    NSUInteger sinks = 0;
    for (NSUInteger i = 0; i < 4; ++i) {
        bool needsSink = !targets[i];
        for (NSUInteger j = 0; j < i; ++j) needsSink |= targets[i] == targets[j];
        if (needsSink) {
            if (!sinks) targets[i] = res.synthDiscardTex;
            else {
                if (res.extraSynthSinks.count < sinks) {
                    id<MTLTexture> sink = makePrivateTexture(res.device, targets[0].width, targets[0].height,
                        MTLPixelFormatRGBA16Float, MTLTextureUsageRenderTarget, @"MRTX_SynthExtraDiscard");
                    if (!sink) {
                        MRTXFullReportError(@"planb_mrt", @"Unable to allocate distinct discard texture");
                        return NO;
                    }
                    [res.extraSynthSinks addObject:sink];
                }
                targets[i] = res.extraSynthSinks[sinks - 1];
            }
            ++sinks;
        }
        if (targets[i].width != res.worldColor.width || targets[i].height != res.worldColor.height ||
            targets[i].sampleCount != 1) {
            MRTXFullReportError(@"planb_mrt", [NSString stringWithFormat:@"Incompatible dimensions or samples on MRT %lu (%@)",
                                 (unsigned long)i, targets[i].label]);
            return NO;
        }
    }
    return YES;
}

static id<MTLRenderPipelineState> planBSeedCopy(MRTXRenderResources *res, MTLPixelFormat fmt) {
    if (fmt == MTLPixelFormatRGBA16Float) return res.rgba16fCopyPSO;
    if (!res.seedCopyPSOs) res.seedCopyPSOs = [NSMutableDictionary dictionary];
    id<MTLRenderPipelineState> pso = res.seedCopyPSOs[@(fmt)];
    if (!pso) {
        NSError *error = nil;
        id<MTLFunction> vs = [res.shaderLibrary newFunctionWithName:@"mrtx_fullscreen_vs"];
        pso = buildFullscreenPSO(res, vs, @"mrtx_copy_fs", fmt, @"MRTX_Seed", nullptr, &error);
        if (!pso) {
            MRTXFullReportError(@"planb_seed", [NSString stringWithFormat:@"Copy PSO fmt=%lu failed: %@",
                (unsigned long)fmt, error.localizedDescription ?: @"missing copy entry point"]);
            return nil;
        }
        res.seedCopyPSOs[@(fmt)] = pso;
    }
    return pso;
}

static BOOL encodeSynthGBuffer(id<MTLCommandBuffer> cmdBuf,
                               const metalrtx::MRTXSynthGBufferUniforms &su,
                               const metalrtx::MRTXExtendedUniforms &eu,
                               id<MTLTexture> __strong const *arr) {
    MRTXRenderResources *res = g_res;
    if (!cmdBuf || !res.worldColor || !res.worldDepth || !res.opaqueDepthTex) return NO;
    const uint64_t key = planBMRTKey(arr);
    if (!res.synthGBufferPSO || res.synthMRTKey != key) {
        MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new];
        pd.label = @"MRTX_SynthGBuffer";
        pd.vertexFunction = [res.shaderLibrary newFunctionWithName:@"mrtx_fullscreen_vs"];
        pd.fragmentFunction = [res.shaderLibrary newFunctionWithName:@"mrtx_synth_gbuffer_frag"];
        planBSetMRTFormats(pd, arr);
        NSError *error = nil;
        res.synthGBufferPSO = pd.vertexFunction && pd.fragmentFunction
            ? [res.device newRenderPipelineStateWithDescriptor:pd error:&error] : nil;
        if (!res.synthGBufferPSO) {
            MRTXFullReportError(@"planb_synth", [NSString stringWithFormat:@"MRT=%016llx: %@",
                (unsigned long long)key, error.localizedDescription ?: @"missing synth vertex/fragment entry point"]);
            return NO;
        }
        res.synthMRTKey = key;
        MRTXSessionLogAppend([NSString stringWithFormat:@"[SYNTH_PSO] MRT=%016llx", (unsigned long long)key]);
    }
    MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
    for (NSUInteger i = 0; i < 4; ++i) {
        rpd.colorAttachments[i].texture = arr[i];
        rpd.colorAttachments[i].loadAction = MTLLoadActionDontCare;
        rpd.colorAttachments[i].storeAction = MTLStoreActionStore;
    }

    SEL encSel = @selector(renderCommandEncoderWithDescriptor:);
    IMP origEncImp = getOrigImp(cmdBuf, encSel);
    if (!origEncImp) return NO;
    id<MTLRenderCommandEncoder> enc =
        reinterpret_cast<id<MTLRenderCommandEncoder> (*)(id, SEL, MTLRenderPassDescriptor *)>(origEncImp)(cmdBuf, encSel, rpd);
    if (!enc) return NO;

    enc.label = @"MRTX_SynthGBufferPrePass";
    [enc setRenderPipelineState:res.synthGBufferPSO];
    [enc setFragmentTexture:res.worldColor atIndex:0];
    [enc setFragmentTexture:res.worldDepth atIndex:1];
    [enc setFragmentTexture:res.opaqueDepthTex atIndex:2];
    id<MTLTexture> shTex = (su.ssShadowsEnabled > 0.5f && res.ssShadowTex) ? res.ssShadowTex : res.shadowWhiteTex;
    [enc setFragmentTexture:shTex atIndex:3];
    if (res.linearSampler) [enc setFragmentSamplerState:res.linearSampler atIndex:0];
    if (res.nearestSampler) [enc setFragmentSamplerState:res.nearestSampler atIndex:1];
    [enc setFragmentBytes:&su length:sizeof(su) atIndex:0];
    [enc setFragmentBytes:eu.gbufferProjectionInverse length:sizeof(eu.gbufferProjectionInverse) atIndex:1];
    [enc setFragmentBytes:eu.gbufferModelViewInverse length:sizeof(eu.gbufferModelViewInverse) atIndex:2];
    [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [enc endEncoding];
    recordPassGraphDescriptor(rpd, @"MRTX_SynthGBufferPrePass", nil, true, 1);
    return YES;
}

void encodeVVGBufferBridge(id<MTLCommandBuffer> cmdBuf,
                           const metalrtx::MRTXSynthGBufferUniforms &su,
                           const float uViewColMajor[16],
                           float expGain,
                           id<MTLTexture> outScene,
                           id<MTLTexture> outLightmap,
                           id<MTLTexture> outNormal,
                           id<MTLTexture> outMaterial) {
    if (planBModeActive()) return;
    MRTXRenderResources *res = g_res;
    if (!cmdBuf || !res || !res.vvGbufBridgePSO || !res.vvGbufC1 || !res.vvGbufC2 || !res.vvOpaqueDepthTex) return;
    if (!outScene || !res.synthDiscardTex) return;

    id<MTLTexture> t0 = outScene;
    id<MTLTexture> t1 = (outLightmap && outLightmap != t0) ? outLightmap : res.synthDiscardTex;
    id<MTLTexture> t2 = (outNormal && outNormal != t0 && outNormal != t1) ? outNormal : res.synthDiscardTex;
    id<MTLTexture> t3 = (outMaterial && outMaterial != t0 && outMaterial != t1 && outMaterial != t2) ? outMaterial : res.synthDiscardTex;

    MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
    id<MTLTexture> arr[4] = {t0, t1, t2, t3};
    for (NSUInteger i = 0; i < 4; ++i) {
        rpd.colorAttachments[i].texture = arr[i];
        rpd.colorAttachments[i].loadAction = MTLLoadActionDontCare;
        rpd.colorAttachments[i].storeAction = MTLStoreActionStore;
    }

    SEL encSel = @selector(renderCommandEncoderWithDescriptor:);
    IMP origEncImp = getOrigImp(cmdBuf, encSel);
    if (!origEncImp) return;
    id<MTLRenderCommandEncoder> enc =
        reinterpret_cast<id<MTLRenderCommandEncoder> (*)(id, SEL, MTLRenderPassDescriptor *)>(origEncImp)(cmdBuf, encSel, rpd);
    if (!enc) return;

    const float safeGain = std::isfinite(expGain) ? std::clamp(expGain, 1.0f, 14.0f) : 1.0f;
    const bool hasC0 = (res.vvGbufC0 != nil && res.vvGbufC0.pixelFormat == MTLPixelFormatRGBA16Uint);
    const bool hasC1 = (res.vvGbufC1 != nil && res.vvGbufC1.pixelFormat == MTLPixelFormatRGBA8Unorm);
    // bridgeMeta: x=expGain, y=hasC1, z=hasC0, w=hasMCEntity (0 when using 1x1 zero fallback).
    float bridgeMeta[4] = {
        safeGain,
        hasC1 ? 1.0f : 0.0f,
        hasC0 ? 1.0f : 0.0f,
        0.0f
    };
    enc.label = @"MRTX_VVGBufferBridge";
    [enc setRenderPipelineState:res.vvGbufBridgePSO];
    [enc setFragmentTexture:(res.vvGbufC0 ?: res.vvMCEntityZeroTex) atIndex:0];
    [enc setFragmentTexture:res.vvGbufC1 atIndex:1];
    [enc setFragmentTexture:res.vvGbufC2 atIndex:2];
    [enc setFragmentTexture:res.vvOpaqueDepthTex atIndex:3];
    [enc setFragmentTexture:(res.vvPostWaterDepthTex ?: res.vvOpaqueDepthTex) atIndex:4];
    [enc setFragmentTexture:(res.vvLitHDRTex ?: res.vvGbufC1) atIndex:5];
    [enc setFragmentTexture:res.vvMCEntityZeroTex atIndex:6];
    if (res.linearSampler) [enc setFragmentSamplerState:res.linearSampler atIndex:0];
    if (res.nearestSampler) [enc setFragmentSamplerState:res.nearestSampler atIndex:1];
    [enc setFragmentBytes:&su length:sizeof(su) atIndex:0];
    [enc setFragmentBytes:uViewColMajor length:(sizeof(float) * 16) atIndex:1];
    [enc setFragmentBytes:bridgeMeta length:sizeof(bridgeMeta) atIndex:2];
    [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [enc endEncoding];
    recordPassGraphDescriptor(rpd, @"MRTX_VVGBufferBridge", nil, true, 1);
}

void encodeVVDebugView(id<MTLCommandBuffer> cmdBuf,
                       id<MTLTexture> target,
                       const ActiveWorldFrame &frame) {
    MRTXRenderResources *res = g_res;
    if (!cmdBuf || !target || !res || !res.vvDebugViewPSO) return;

    const BOOL manualNow = manualProbeRequested().exchange(false, std::memory_order_acq_rel);
    if (manualNow) {
        std::lock_guard<std::mutex> lock(passGraphMutex());
        passGraphTag() = fromNSString([NSString stringWithFormat:@"VVDebug/%d", frame.settings.vvDebugView]);
        passGraphArmed().store(true, std::memory_order_release);
    }

    id<MTLTexture> c1 = (res.vvGbufC1 && (res.vvGbufC1.usage & MTLTextureUsageShaderRead) != 0)
        ? res.vvGbufC1 : (res.worldColor ?: res.shadowWhiteTex);
    id<MTLTexture> c2 = (res.vvGbufC2 && (res.vvGbufC2.usage & MTLTextureUsageShaderRead) != 0)
        ? res.vvGbufC2 : (res.gbufNormalWaterTex ?: res.shadowWhiteTex);
    id<MTLTexture> dR32 = res.vvPostWaterDepthTex ?: (res.vvOpaqueDepthTex ?: res.depthWhiteTex);
    id<MTLTexture> sh0 = (res.vvShadowR32Tex && (res.vvShadowR32Tex.usage & MTLTextureUsageShaderRead) != 0)
        ? res.vvShadowR32Tex : res.depthWhiteTex;
    id<MTLTexture> lit = (res.vvLitHDRTex && (res.vvLitHDRTex.usage & MTLTextureUsageShaderRead) != 0)
        ? res.vvLitHDRTex : c1;
    if (!c1 || !c2 || !dR32 || !sh0 || !lit) return;

    MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
    rpd.colorAttachments[0].texture = target;
    rpd.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    rpd.colorAttachments[0].storeAction = MTLStoreActionStore;

    SEL encSel = @selector(renderCommandEncoderWithDescriptor:);
    IMP origEncImp = getOrigImp(cmdBuf, encSel);
    if (!origEncImp) return;
    id<MTLRenderCommandEncoder> enc =
        reinterpret_cast<id<MTLRenderCommandEncoder> (*)(id, SEL, MTLRenderPassDescriptor *)>(origEncImp)(cmdBuf, encSel, rpd);
    if (!enc) return;

    metalrtx::PostProcessUniforms u{};
    u.exposure = static_cast<float>(frame.settings.vvDebugView);
    u.isDepthReversed = 0.0f;
    u.nearPlane = 0.025f;
    u.farPlane = 512.0f;
    u.texelSizeX = 1.0f / static_cast<float>(std::max<NSUInteger>(target.width, 1));
    u.texelSizeY = 1.0f / static_cast<float>(std::max<NSUInteger>(target.height, 1));

    enc.label = @"MRTX_VVDebugView";
    [enc setRenderPipelineState:res.vvDebugViewPSO];
    [enc setFragmentTexture:c1 atIndex:0];
    [enc setFragmentTexture:c2 atIndex:1];
    [enc setFragmentTexture:dR32 atIndex:2];
    [enc setFragmentTexture:sh0 atIndex:3];
    [enc setFragmentTexture:lit atIndex:4];
    if (res.linearSampler)  [enc setFragmentSamplerState:res.linearSampler atIndex:0];
    if (res.nearestSampler) [enc setFragmentSamplerState:res.nearestSampler atIndex:1];
    [enc setFragmentBytes:&u length:sizeof(u) atIndex:0];
    [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [enc endEncoding];
    recordPassGraphDescriptor(rpd, @"MRTX_VVDebugView", nil, true, 1);
}

void setIdentity4x4(float m[16]) {
    for (int i = 0; i < 16; ++i) m[i] = (i % 5 == 0) ? 1.0f : 0.0f;
}

void makePerspectiveMatrix4x4(float fovYRad, float aspect, float nearZ, float farZ, bool reversedZ, float out[16]) {
    std::memset(out, 0, sizeof(float) * 16);
    float safeAspect = std::max(aspect, 0.01f);
    float safeNear = std::max(nearZ, 0.001f);
    float safeFar = std::max(farZ, safeNear + 1.0f);
    float f = 1.0f / std::tan(fovYRad * 0.5f);
    out[0] = f / safeAspect;
    out[5] = f;
    out[11] = -1.0f;
    if (!reversedZ) {
        out[10] = safeFar / (safeNear - safeFar);
        out[14] = (safeFar * safeNear) / (safeNear - safeFar);
    } else {
        out[10] = safeNear / (safeFar - safeNear);
        out[14] = (safeFar * safeNear) / (safeFar - safeNear);
    }
}

float g_lastSniffedFrameTime = 0.0f;
uint32_t g_stagnantFrameTimeCount = 0;

float resolveGuaranteedFrameTime(const ActiveWorldFrame &frame) {
    float fallback = static_cast<float>(std::fmod(CACurrentMediaTime(), 3600.0));
    if (!frame.hasLiveFrameTime || !std::isfinite(frame.liveFrameTime) || frame.liveFrameTime <= 0.0f) {
        return fallback;
    }
    std::lock_guard<std::mutex> lock(renderMutex());
    if (std::fabs(frame.liveFrameTime - g_lastSniffedFrameTime) < 1e-4f) {
        if (g_stagnantFrameTimeCount < 1000) g_stagnantFrameTimeCount++;
    } else {
        g_lastSniffedFrameTime = frame.liveFrameTime;
        g_stagnantFrameTimeCount = 0;
    }
    return (g_stagnantFrameTimeCount < 2) ? frame.liveFrameTime : fallback;
}

bool invertMatrix4x4(const float m[16], float out[16]) {
    float inv[16];
    inv[0] = m[5]  * m[10] * m[15] - m[5]  * m[11] * m[14] - m[9]  * m[6]  * m[15] +
             m[9]  * m[7]  * m[14] + m[13] * m[6]  * m[11] - m[13] * m[7]  * m[10];
    inv[4] = -m[4] * m[10] * m[15] + m[4]  * m[11] * m[14] + m[8]  * m[6]  * m[15] -
             m[8]  * m[7]  * m[14] - m[12] * m[6]  * m[11] + m[12] * m[7]  * m[10];
    inv[8] = m[4]  * m[9]  * m[15] - m[4]  * m[11] * m[13] - m[8]  * m[5]  * m[15] +
             m[8]  * m[7]  * m[13] + m[12] * m[5]  * m[11] - m[12] * m[7]  * m[9];
    inv[12] = -m[4] * m[9] * m[14] + m[4]  * m[10] * m[13] + m[8]  * m[5]  * m[14] -
              m[8]  * m[6] * m[13] - m[12] * m[5]  * m[10] + m[12] * m[6]  * m[9];

    inv[1] = -m[1] * m[10] * m[15] + m[1]  * m[11] * m[14] + m[9]  * m[2]  * m[15] -
             m[9]  * m[3]  * m[14] - m[13] * m[2]  * m[11] + m[13] * m[3]  * m[10];
    inv[5] = m[0]  * m[10] * m[15] - m[0]  * m[11] * m[14] - m[8]  * m[2]  * m[15] +
             m[8]  * m[3]  * m[14] + m[12] * m[2]  * m[11] - m[12] * m[3]  * m[10];
    inv[9] = -m[0] * m[9]  * m[15] + m[0]  * m[11] * m[13] + m[8]  * m[1]  * m[15] -
             m[8]  * m[3]  * m[13] - m[12] * m[1]  * m[11] + m[12] * m[3]  * m[9];
    inv[13] = m[0] * m[9]  * m[14] - m[0]  * m[10] * m[13] - m[8]  * m[1]  * m[14] +
              m[8] * m[2]  * m[13] + m[12] * m[1]  * m[10] - m[12] * m[2]  * m[9];

    inv[2] = m[1]  * m[6] * m[15] - m[1]  * m[7] * m[14] - m[5]  * m[2] * m[15] +
             m[5]  * m[3] * m[14] + m[13] * m[2] * m[7]  - m[13] * m[3] * m[6];
    inv[6] = -m[0] * m[6] * m[15] + m[0]  * m[7] * m[14] + m[4]  * m[2] * m[15] -
             m[4]  * m[3] * m[14] - m[12] * m[2] * m[7]  + m[12] * m[3] * m[6];
    inv[10] = m[0] * m[5] * m[15] - m[0]  * m[7] * m[13] - m[4]  * m[1] * m[15] +
              m[4] * m[3] * m[13] + m[12] * m[1] * m[7]  - m[12] * m[3] * m[5];
    inv[14] = -m[0]* m[5] * m[14] + m[0]  * m[6] * m[13] + m[4]  * m[1] * m[14] -
              m[4] * m[2] * m[13] - m[12] * m[1] * m[6]  + m[12] * m[2] * m[5];

    inv[3] = -m[1] * m[6] * m[11] + m[1] * m[7] * m[10] + m[5] * m[2] * m[11] -
             m[5]  * m[3] * m[10] - m[9] * m[2] * m[7]  + m[9] * m[3] * m[6];
    inv[7] = m[0]  * m[6] * m[11] - m[0] * m[7] * m[10] - m[4] * m[2] * m[11] +
             m[4]  * m[3] * m[10] + m[8] * m[2] * m[7]  - m[8] * m[3] * m[6];
    inv[11] = -m[0]* m[5] * m[11] + m[0] * m[7] * m[9]  + m[4] * m[1] * m[11] -
              m[4] * m[3] * m[9]  - m[8] * m[1] * m[7]  + m[8] * m[3] * m[5];
    inv[15] = m[0] * m[5] * m[10] - m[0] * m[6] * m[9]  - m[4] * m[1] * m[10] +
              m[4] * m[2] * m[9]  + m[8] * m[1] * m[6]  - m[8] * m[2] * m[5];

    float det = m[0] * inv[0] + m[1] * inv[4] + m[2] * inv[8] + m[3] * inv[12];
    if (!std::isfinite(det) || std::fabs(det) < 1e-8f) {
        return false;
    }
    float invDet = 1.0f / det;
    for (int i = 0; i < 16; ++i) {
        float v = inv[i] * invDet;
        if (!std::isfinite(v)) return false;
        out[i] = v;
    }
    return true;
}

static inline void normalize3(float v[3], float fx, float fy, float fz) {
    float lenSq = v[0] * v[0] + v[1] * v[1] + v[2] * v[2];
    if (!std::isfinite(lenSq) || lenSq <= 1e-8f) {
        v[0] = fx; v[1] = fy; v[2] = fz;
        return;
    }
    float inv = 1.0f / std::sqrt(lenSq);
    v[0] *= inv; v[1] *= inv; v[2] *= inv;
}

static inline void mulBasis3x3Vec3(const float b[9], const float inV[3], float outV[3]) {
    outV[0] = b[0] * inV[0] + b[1] * inV[1] + b[2] * inV[2];
    outV[1] = b[3] * inV[0] + b[4] * inV[1] + b[5] * inV[2];
    outV[2] = b[6] * inV[0] + b[7] * inV[1] + b[8] * inV[2];
}

static inline float lerpF(float a, float b, float t) {
    return a + (b - a) * std::clamp(t, 0.0f, 1.0f);
}

static inline NSInteger parseColortexSlotRuntime(NSString *name) {
    return name.length ? planb::parseSlot(name.lowercaseString.UTF8String ?: "") : -1;
}

static inline bool isVVCubemapSize(NSUInteger w, NSUInteger h) {
    return (w == h) && (w == 256 || w == 128 || w == 64 || w == 32 || w == 16);
}

static inline bool vvLabelContainsCI(const char *haystack, const char *needle) {
    if (!haystack || !needle || !haystack[0] || !needle[0]) return false;
    auto toLow = [](unsigned char ch) -> unsigned char {
        return (ch >= 'A' && ch <= 'Z') ? static_cast<unsigned char>(ch + ('a' - 'A')) : ch;
    };
    for (const char *h = haystack; *h; ++h) {
        const char *p = h;
        const char *q = needle;
        while (*p && *q && toLow(static_cast<unsigned char>(*p)) == toLow(static_cast<unsigned char>(*q))) {
            ++p;
            ++q;
        }
        if (*q == '\0') return true;
    }
    return false;
}

// Safe signature-based VV pass classifier (Critical Override #1: NEVER skips P42/P43 water or P71-P73 UI/atlas).
static inline VVPassClass classifyVVPass(const VVPassDescSig &s) {
    // 1. Explicit UI / HUD / Renoir / ImGui preservation (P71-P72) — NEVER skip.
    if (vvLabelContainsCI(s.label, "ui") ||
        vvLabelContainsCI(s.label, "hud") ||
        vvLabelContainsCI(s.label, "renoir") ||
        vvLabelContainsCI(s.label, "imgui") ||
        vvLabelContainsCI(s.label, "text") ||
        vvLabelContainsCI(s.label, "font")) {
        return VVPassClass::UIOrHUD;
    }
    // 2. Explicit Atlas / Glyph / Mipmap preservation (P73) — NEVER skip.
    if (vvLabelContainsCI(s.label, "atlas") ||
        vvLabelContainsCI(s.label, "glyph") ||
        vvLabelContainsCI(s.label, "mipmap") ||
        vvLabelContainsCI(s.label, "lightmap")) {
        return VVPassClass::AtlasOrMipUpdate;
    }
    // 3. Explicit WaterPrepass (P42 DoWaterSurfaceBuffer / P43 DepthAndNormal) — NEVER skip.
    if (vvLabelContainsCI(s.label, "waterprepass") ||
        vvLabelContainsCI(s.label, "dowatersurfacebuffer") ||
        vvLabelContainsCI(s.label, "depthandnormal")) {
        return (s.colorCount == 3) ? VVPassClass::GeometryPrepass : VVPassClass::WaterDepthNormal;
    }
    // 4. Primary shadow cascade 0 (P18 2048x2048 Depth32Float) — NEVER skip.
    if (s.colorCount == 0 && s.hasDepth &&
        s.dFmt == static_cast<NSUInteger>(MTLPixelFormatDepth32Float) &&
        s.dW == 2048 && s.dH == 2048) {
        return VVPassClass::ShadowCascade0;
    }
    // 5. Full-res 3-MRT G-buffer geometry prepass (P06/P07/P08 opaque OR P42 WaterPrepass::DoWaterSurfaceBuffer).
    if (s.colorCount == 3 && s.hasDepth &&
        s.c0Type == static_cast<NSUInteger>(MTLTextureType2D) &&
        s.c1Type == static_cast<NSUInteger>(MTLTextureType2D) &&
        s.c2Type == static_cast<NSUInteger>(MTLTextureType2D) &&
        !isVVCubemapSize(s.c0W, s.c0H) &&
        s.c0W >= 1024 && s.c0H >= 512 &&
        s.c1W == s.c0W && s.c1H == s.c0H &&
        s.c2W == s.c0W && s.c2H == s.c0H &&
        s.c0Fmt == static_cast<NSUInteger>(MTLPixelFormatRGBA16Uint) &&
        s.c1Fmt == static_cast<NSUInteger>(MTLPixelFormatRGBA8Unorm) &&
        s.c2Fmt == static_cast<NSUInteger>(MTLPixelFormatRGBA16Float) &&
        s.dFmt == static_cast<NSUInteger>(MTLPixelFormatDepth32Float_Stencil8)) {
        return VVPassClass::GeometryPrepass;
    }
    // 6. ANY pass attaching full-res Depth32Float_Stencil8 (P43 DepthAndNormal, post-water depth, opaque prepasses) — NEVER skip.
    if (s.hasDepth &&
        s.dFmt == static_cast<NSUInteger>(MTLPixelFormatDepth32Float_Stencil8) &&
        s.gbufW >= 1024 && s.gbufH >= 512 &&
        s.dW == s.gbufW && s.dH == s.gbufH) {
        return VVPassClass::WaterDepthNormal;
    }
    // 7. Drawable swapchain targets: P69-P70 ToneMapping vs P71-P72 UI/HUD — NEVER skip.
    if (s.c0IsDrawable) {
        if (vvLabelContainsCI(s.label, "tonemap")) {
            return VVPassClass::CompositeTonemap;
        }
        if (s.c0Load == static_cast<NSUInteger>(MTLLoadActionLoad)) {
            return VVPassClass::UIOrHUD;
        }
        return s.hasSeenShadow ? VVPassClass::CompositeTonemap : VVPassClass::UIOrHUD;
    }
    // 8. Non-deferred / atlas protection: RGBA8Unorm single-output without depth outside shadow/deferred phase.
    if (!s.hasSeenShadow && s.colorCount == 1 && !s.hasDepth &&
        s.c0Fmt == static_cast<NSUInteger>(MTLPixelFormatRGBA8Unorm)) {
        return VVPassClass::AtlasOrMipUpdate;
    }
    // 9. From here on, only classify post-shadow, depth-free, non-drawable, 2D passes as skippable.
    if (!s.hasSeenShadow || s.hasDepth || s.c0IsDrawable ||
        s.c0Type != static_cast<NSUInteger>(MTLTextureType2D) ||
        s.gbufW < 1024 || s.gbufH < 512 ||
        isVVCubemapSize(s.c0W, s.c0H)) {
        return VVPassClass::Keep;
    }
    const bool isRG11 = (s.c0Fmt == static_cast<NSUInteger>(MTLPixelFormatRG11B10Float));
    const bool isRGBA16F = (s.c0Fmt == static_cast<NSUInteger>(MTLPixelFormatRGBA16Float));
    // 9a. DirectionalLightingPass (capture 0x160/0x5e0/0x800 + shadowtex0 BEFORE skipping draws!).
    if (vvLabelContainsCI(s.label, "directionallighting") ||
        (s.colorCount == 2 && isRG11 &&
         s.c1Fmt == static_cast<NSUInteger>(MTLPixelFormatRG11B10Float) &&
         s.c0W == s.gbufW && s.c0H == s.gbufH)) {
        return VVPassClass::DeferredDirectionalLight;
    }
    // 9b. Explicit 12-pass Bloom pyramid (P57-P68 RTXPostFX.Bloom).
    if (vvLabelContainsCI(s.label, "bloom")) {
        return (isRG11 || isRGBA16F) ? VVPassClass::BloomPyramid : VVPassClass::Keep;
    }
    // 9c. Redundant deferred lighting / SSR / volumetrics / caustics / DeferredWater (P39-P41, P44-P56).
    if (vvLabelContainsCI(s.label, "deferredwater") ||
        vvLabelContainsCI(s.label, "caustics") ||
        vvLabelContainsCI(s.label, "indirectspecular") ||
        vvLabelContainsCI(s.label, "surfaceradiance") ||
        vvLabelContainsCI(s.label, "discreteindirect") ||
        vvLabelContainsCI(s.label, "volumetric") ||
        vvLabelContainsCI(s.label, "scattering")) {
        return VVPassClass::DeferredRedundant;
    }
    // 9d. Signature match for DiscreteIndirectCombinedLightingPass (3x RG11B10Float, no depth).
    if (s.colorCount == 3 && isRG11 &&
        s.c1Fmt == static_cast<NSUInteger>(MTLPixelFormatRG11B10Float) &&
        s.c2Fmt == static_cast<NSUInteger>(MTLPixelFormatRG11B10Float) &&
        s.c0W >= s.gbufW / 4 && s.c0H >= s.gbufH / 4 &&
        s.c0W <= s.gbufW && s.c0H <= s.gbufH) {
        return VVPassClass::DeferredRedundant;
    }
    // 9e. Signature match for full/half-res RG11B10Float deferred lighting / SSR / water-composite passes.
    if (s.colorCount == 1 && isRG11 &&
        s.c0W >= s.gbufW / 2 && s.c0H >= s.gbufH / 2 &&
        s.c0W <= s.gbufW && s.c0H <= s.gbufH) {
        return VVPassClass::DeferredRedundant;
    }
    // 9f. Signature match for downscaled bloom pyramid levels (<= half-res RG11B10Float, non-square, >= 4x4)
    //     after DirectionalLightingPass; NEVER matches RGBA8Unorm P73 atlas updates.
    if (s.sawDirLight && s.colorCount == 1 && isRG11 &&
        s.c0W >= 4 && s.c0H >= 4 &&
        s.c0W <= s.gbufW / 2 && s.c0H <= s.gbufH / 2) {
        return VVPassClass::BloomPyramid;
    }
    return VVPassClass::Keep;
}

static inline bool isVVPassSkippable(VVPassClass cls) {
    return (cls == VVPassClass::DeferredDirectionalLight ||
            cls == VVPassClass::DeferredRedundant ||
            cls == VVPassClass::BloomPyramid);
}

static bool isJavaPackReadyForVVSkip(MRTXCompiledPack *pack) {
    if (!pack || !pack.ready || !pack.hasFinalPass || !pack.needsSynthGBuffer || !pack.info) return false;
    return ![pack.info.packType isEqualToString:@"native_metal"];
}

static void recordGeomBufOffset(const char *tag, uint32_t index, uint64_t offset, uint64_t length) {
    if (geomCheckDone().load(std::memory_order_relaxed)) return;
    if (!tag || offset == 0) return;
    uint64_t h = fnv1a64(std::string(tag));
    h ^= (uint64_t(index) * 0x9E3779B97F4A7C15ULL);
    h ^= (offset << 7) ^ (length >> 3);
    std::lock_guard<std::mutex> lock(geomCheckMutex());
    GeomRuntimeCheckState &gs = geomCheckState();
    if (gs.offsets.size() >= 16) return;
    if (!gs.offsetHashes.insert(h).second) return;
    GeomBufOffsetRec rec{};
    std::snprintf(rec.tag, sizeof(rec.tag), "%s", tag);
    rec.index = index;
    rec.offset = offset;
    rec.length = length;
    gs.offsets.push_back(rec);
}

static void emitGeomRuntimeCheckAsync(uint32_t frameNum,
                                      int32_t idxP06, int32_t idxP07, int32_t idxP08, int32_t idxP18,
                                      int32_t idxP42, int32_t idxP43, int32_t idxDirLight,
                                      int32_t idxBloomFirst, int32_t idxBloomLast,
                                      int32_t idxTonemap, int32_t idxUIFirst,
                                      uint32_t totalPasses) {
    if (!g_ioQueue) return;
    std::vector<GeomVertexLayoutRec> layoutsSnap;
    std::vector<GeomBufOffsetRec> offsetsSnap;
    {
        std::lock_guard<std::mutex> lock(geomCheckMutex());
        layoutsSnap = geomCheckState().layouts;
        offsetsSnap = geomCheckState().offsets;
    }
    dispatch_async(g_ioQueue, ^{
        @autoreleasepool {
            NSMutableString *out = [NSMutableString stringWithFormat:
                @"\n[%@] [GEOM_RUNTIME_CHECK frame=%u] totalPasses=%u indices={P06=%d P07=%d P08=%d P18=%d P42=%d P43=%d DirLight=%d Bloom=%d..%d ToneMap=%d UI=%d}\n",
                [NSDate date], frameNum, totalPasses,
                idxP06, idxP07, idxP08, idxP18, idxP42, idxP43, idxDirLight,
                idxBloomFirst, idxBloomLast, idxTonemap, idxUIFirst];
            [out appendFormat:@"  RingBufOffsets(%lu):\n", (unsigned long)offsetsSnap.size()];
            for (const auto &o : offsetsSnap) {
                [out appendFormat:@"    %s[%u] offset=%llu (0x%llx) len=%llu\n",
                                  o.tag, o.index,
                                  (unsigned long long)o.offset, (unsigned long long)o.offset,
                                  (unsigned long long)o.length];
            }
            [out appendFormat:@"  VertexLayouts(%lu):\n", (unsigned long)layoutsSnap.size()];
            size_t cap = std::min<size_t>(layoutsSnap.size(), 16);
            for (size_t i = 0; i < cap; ++i) {
                const auto &l = layoutsSnap[i];
                [out appendFormat:@"    [%zu] lbl=%s cFmts=(%lu,%lu,%lu,%lu) dFmt=%lu layouts=%u attrs=%u",
                                  i, l.label[0] ? l.label : "-",
                                  (unsigned long)l.colorFmts[0], (unsigned long)l.colorFmts[1],
                                  (unsigned long)l.colorFmts[2], (unsigned long)l.colorFmts[3],
                                  (unsigned long)l.depthFmt, l.layoutCount, l.attrCount];
                for (uint8_t li = 0; li < l.layoutCount; ++li) {
                    if (l.strides[li] > 0) {
                        [out appendFormat:@" L%u:s=%lu", li, (unsigned long)l.strides[li]];
                    }
                }
                for (uint8_t ai = 0; ai < l.attrCount; ++ai) {
                    const auto &a = l.attrs[ai];
                    if (a.format > 0) {
                        [out appendFormat:@" A%u:f=%lu@%lu/b%lu",
                                          ai, (unsigned long)a.format,
                                          (unsigned long)a.offset, (unsigned long)a.bufferIndex];
                    }
                }
                [out appendString:@"\n"];
            }
            MRTXSessionLogAppend(out);
        }
    });
}

static inline void computeVVAdaptiveExposureAndEye(const float stats[8],
                                                   int timeOverride,
                                                   bool hasPrevGain,
                                                   float prevGain,
                                                   float &outGain,
                                                   float &outEyeSky,
                                                   float &outEyeBlock) {
    const float terrLit = stats[0];
    const float terrAlb = stats[1];
    const float allLit  = stats[2];
    const float maxLit  = stats[3];
    const float skyFrac = stats[4];
    const float terrCnt = stats[5];
    const float avgWarm = stats[7];

    // If no valid sample yet, start at a conservative 4.5x pre-exposure uplift for VV RG11B10Float.
    if (!std::isfinite(terrLit) || !std::isfinite(allLit) || (terrCnt < 1.0f && maxLit <= 1e-5f)) {
        outGain = hasPrevGain ? std::clamp(prevGain, 1.0f, 14.0f) : 4.5f;
        outEyeSky = 220.0f;
        outEyeBlock = 0.0f;
        return;
    }

    const float refLit = (terrCnt >= 8.0f) ? terrLit : allLit;
    const float baseAlb = std::clamp(terrAlb, 0.20f, 0.65f);
    // Keep night scenes atmospheric (not blown into noon) while pulling 10x dark pre-exposure terrain into Iris range.
    const bool forcedNight = (timeOverride == 3);
    const bool forcedSunset = (timeOverride == 2);
    const float targetLit = forcedNight ? 0.18f : (forcedSunset ? 0.28f : std::clamp(baseAlb * 0.85f, 0.32f, 0.55f));
    float rawGain = targetLit / std::max(refLit, 0.005f);
    // Protect bright emissives/highlights from extreme multiplication while letting bloom pop (> 1.2).
    if (std::isfinite(maxLit) && maxLit > 0.25f) {
        rawGain = std::min(rawGain, std::max(1.0f, 8.0f / maxLit));
    }
    rawGain = std::clamp(rawGain, 1.0f, 14.0f);

    if (!hasPrevGain || !std::isfinite(prevGain)) {
        outGain = rawGain;
    } else {
        outGain = std::clamp(prevGain + (rawGain - prevGain) * 0.12f, 1.0f, 14.0f);
    }

    const float normLit = refLit * outGain;
    const float normRatio = std::clamp(normLit / std::max(terrAlb, 0.04f), 0.0f, 2.0f);
    const float skyOpen = std::clamp(std::max(skyFrac * 1.35f, normRatio * 0.95f), 0.08f, 1.0f);
    const float blkOpen = (normLit > 0.12f) ? std::clamp(avgWarm * outGain * 1.4f, 0.0f, 1.0f) : 0.0f;
    outEyeSky = skyOpen * 240.0f;
    outEyeBlock = blkOpen * 240.0f;
}

static void encodeVVExposureSample(id<MTLCommandBuffer> cmdBuf) {
    MRTXRenderResources *res = g_res;
    if (!cmdBuf || !res || !res.vvExpPSO || !res.vvExpReadbackBuf ||
        !res.vvLitHDRTex || !res.vvGbufC1 || !res.vvOpaqueDepthTex) return;
    if ((res.vvLitHDRTex.usage & MTLTextureUsageShaderRead) == 0 ||
        (res.vvGbufC1.usage & MTLTextureUsageShaderRead) == 0 ||
        (res.vvOpaqueDepthTex.usage & MTLTextureUsageShaderRead) == 0) return;
    id<MTLComputeCommandEncoder> ce = [cmdBuf computeCommandEncoder];
    if (!ce) return;
    ce.label = @"MRTX_VVExposureSample";
    [ce setComputePipelineState:res.vvExpPSO];
    [ce setTexture:res.vvLitHDRTex atIndex:0];
    [ce setTexture:res.vvGbufC1 atIndex:1];
    [ce setTexture:res.vvOpaqueDepthTex atIndex:2];
    [ce setBuffer:res.vvExpReadbackBuf offset:0 atIndex:0];
    [ce dispatchThreads:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
    [ce endEncoding];
}

void populateFrameAndExtendedUniforms(ActiveWorldFrame &frame,
                                      MRTXRenderResources *res,
                                      MRTXCompiledPack *planBPack,
                                      metalrtx::MRTXFrameUniforms &fu,
                                      metalrtx::MRTXExtendedUniforms &eu,
                                      metalrtx::MRTXShadowUniforms *outShadowU) {
    std::memset(&fu, 0, sizeof(fu));
    std::memset(&eu, 0, sizeof(eu));
    if (outShadowU) std::memset(outShadowU, 0, sizeof(*outShadowU));

    const float w = static_cast<float>(std::max<NSUInteger>(res.worldColor.width, 1));
    const float h = static_cast<float>(std::max<NSUInteger>(res.worldColor.height, 1));
    const float aspect = w / std::max(h, 1.0f);
    const float nearZ = (frame.hasLiveNearFar && std::isfinite(frame.liveNearPlane)) ? frame.liveNearPlane : 0.025f;
    const float farZ = (frame.hasLiveNearFar && std::isfinite(frame.liveFarPlane)) ? frame.liveFarPlane : 512.0f;
    const double now = CACurrentMediaTime();
    const float guaranteedTime = resolveGuaranteedFrameTime(frame);
    const uint32_t fc = frameCounter().fetch_add(1, std::memory_order_relaxed);
    const bool isPlanBProj = (std::strcmp(frame.projSrc, "planB") == 0);

    // 1. Camera Projection & ModelView matrices (strictly validated; never pass rotated/singular ViewProj).
    auto isValidProjection = [isPlanBProj](const float m[16]) -> bool {
        const float minDiag = isPlanBProj ? 0.1f : 0.35f;
        const float maxDiag = isPlanBProj ? 8.0f : 4.0f;
        return std::isfinite(m[0]) && std::isfinite(m[5]) && std::isfinite(m[11]) &&
               m[0] > minDiag && m[0] < maxDiag &&
               m[5] > minDiag && m[5] < maxDiag &&
               std::fabs(m[11]) > 0.01f;
    };
    auto isValidOrthonormal3x3 = [](const float b[9]) -> bool {
        for (int i = 0; i < 9; ++i) {
            if (!std::isfinite(b[i])) return false;
        }
        auto lenSq = [](const float *r) { return r[0]*r[0] + r[1]*r[1] + r[2]*r[2]; };
        auto dot3 = [](const float *a, const float *b2) { return a[0]*b2[0] + a[1]*b2[1] + a[2]*b2[2]; };
        const float *r0 = &b[0], *r1 = &b[3], *r2 = &b[6];
        float l0 = lenSq(r0), l1 = lenSq(r1), l2 = lenSq(r2);
        return (l0 > 0.85f && l0 < 1.15f && l1 > 0.85f && l1 < 1.15f && l2 > 0.85f && l2 < 1.15f &&
                std::fabs(dot3(r0, r1)) < 0.08f && std::fabs(dot3(r0, r2)) < 0.08f && std::fabs(dot3(r1, r2)) < 0.08f);
    };

    float proj[16];
    float projInv[16];
    if (frame.hasLiveMatrices && (!planBPack || isPlanBProj) && isValidProjection(frame.liveViewProj)) {
        std::memcpy(proj, frame.liveViewProj, sizeof(proj));
        std::memcpy(projInv, frame.liveInvViewProj, sizeof(projInv));
    } else {
        constexpr float kFovY70Rad = 70.0f * (3.14159265358979323846f / 180.0f);
        if (planBPack) {
            float metal[16];
            makePerspectiveMatrix4x4(kFovY70Rad, aspect, nearZ, farZ, frame.isDepthReversed, metal);
            planBConvertMetalProjToGL(metal, proj);
        } else {
            makePerspectiveMatrix4x4(kFovY70Rad, aspect, 0.05f, 256.0f, frame.isDepthReversed, proj);
        }
        if (!invertMatrix4x4(proj, projInv)) setIdentity4x4(projInv);
    }

    float mv[16];
    float mvInv[16];
    setIdentity4x4(mv);
    if (frame.hasLiveFullView) {
        // Exact verified column-major u_view from _Global + 0x250 (allows identity when looking along -Z).
        std::memcpy(mv, frame.liveFullView, sizeof(mv));
        if (!invertMatrix4x4(mv, mvInv)) {
            setIdentity4x4(mv);
            setIdentity4x4(mvInv);
        }
    } else if (frame.hasLiveCamBasis && isValidOrthonormal3x3(frame.liveCamBasis)) {
        mv[0] = frame.liveCamBasis[0]; mv[1] = frame.liveCamBasis[3]; mv[2]  = frame.liveCamBasis[6];
        mv[4] = frame.liveCamBasis[1]; mv[5] = frame.liveCamBasis[4]; mv[6]  = frame.liveCamBasis[7];
        mv[8] = frame.liveCamBasis[2]; mv[9] = frame.liveCamBasis[5]; mv[10] = frame.liveCamBasis[8];
        if (!invertMatrix4x4(mv, mvInv)) {
            setIdentity4x4(mv);
            setIdentity4x4(mvInv);
        }
    } else {
        setIdentity4x4(mvInv);
    }

    // 2. Time & Weather overrides + smooth exponential damping.
    float dt = 1.0f / 60.0f;
    float worldTime = 6000.0f;
    float rain = 0.0f;
    float wetness = 0.0f;
    float thunder = 0.0f;
    float prevProj[16];
    float prevMV[16];
    float prevCamPos[4] = {0.0f, 64.0f, 0.0f, 1.0f};
    float eyeSmooth[2] = {240.0f, 240.0f};
    float camPos[4] = {0.0f, 64.0f, 0.0f, 1.0f};
    if (frame.hasLiveCamPos &&
        std::isfinite(frame.liveCamPos[0]) &&
        std::isfinite(frame.liveCamPos[1]) &&
        std::isfinite(frame.liveCamPos[2])) {
        camPos[0] = frame.liveCamPos[0];
        camPos[1] = frame.liveCamPos[1];
        camPos[2] = frame.liveCamPos[2];
    }

    {
        std::lock_guard<std::mutex> lock(renderMutex());
        LiveEnvTracker &env = envTracker();
        if (env.autoStartTime <= 0.0) env.autoStartTime = now;
        if (env.lastUpdateTime > 0.0) {
            dt = std::clamp(static_cast<float>(now - env.lastUpdateTime), 1.0f / 240.0f, 0.2f);
        }
        env.lastUpdateTime = now;

        switch (frame.settings.timeOverride) {
            case 1: worldTime = 6000.f; break;
            case 2: worldTime = 12450.f; break;
            case 3: worldTime = 18000.f; break;
            default:
                if (planBPack) {
                    auto sample = planBSelectTime(frame.discTicks, frame.discName, frame.starTicks,
                                                  frame.skyLuma, frame.lightmapLuma, env.lastSolarTicks);
                    frame.timeSource = sample.source;
                    worldTime = sample.ticks;
                    if (frame.discTicks >= 0 || frame.starTicks >= 0)
                        env.lastSolarTicks = worldTime;
                } else {
                    worldTime = static_cast<float>(std::fmod(6000.0 + (now - env.autoStartTime) * 20.0, 24000.0));
                }
        }
        if (frame.settings.timeOverride) frame.timeSource = "override";

        float targetRain = planBPack && frame.weatherDraws && !frame.settings.weatherOverride ? 1.f : 0.f;
        float targetThunder = 0.0f;
        if (frame.settings.weatherOverride == 2) { targetRain = 0.85f; targetThunder = 0.0f; }
        else if (frame.settings.weatherOverride == 3) { targetRain = 1.00f; targetThunder = 0.85f; }

        env.rainStrength = planBApproachWeather(env.rainStrength, targetRain, 2.f, dt);
        env.thunderStrength = planBApproachWeather(env.thunderStrength, targetThunder, 2.f, dt);
        env.wetness = planBApproachWeather(env.wetness, targetRain, targetRain > env.wetness ? .45f : .20f, dt);
        rain = env.rainStrength;
        wetness = env.wetness;
        thunder = env.thunderStrength;

        // Daylight-aware eyeBrightness target (overridden by live VV exposure sampler when available).
        float sunAngleTmp = planBPack ? planBSunAngle(worldTime) : static_cast<float>(std::fmod(worldTime / 24000.0, 1.0));
        float dayFactorTmp = std::clamp(std::sin(sunAngleTmp * 6.2831853f) * 1.8f + 0.35f, 0.0f, 1.0f);
        float targetSkyLight = ((frame.vvActive || planBPack) && frame.hasLiveEyeBrightness)
            ? std::clamp(frame.liveEyeSky, 0.0f, 240.0f)
            : lerpF(80.0f, 240.0f, dayFactorTmp * (1.0f - 0.35f * rain));
        float targetBlockLight = ((frame.vvActive || planBPack) && frame.hasLiveEyeBrightness)
            ? std::clamp(frame.liveEyeBlock, 0.0f, 240.0f)
            : (planBPack ? 0.f : 190.f);
        float eyeRate = 1.0f - std::exp(-dt * 1.5f);
        if (planBPack && !env.planBHistory.token) {
            env.eyeSmooth[0] = targetBlockLight;
            env.eyeSmooth[1] = targetSkyLight;
        }
        env.eyeSmooth[0] = lerpF(env.eyeSmooth[0], targetBlockLight, eyeRate);
        env.eyeSmooth[1] = lerpF(env.eyeSmooth[1], targetSkyLight, eyeRate);
        eyeSmooth[0] = env.eyeSmooth[0];
        eyeSmooth[1] = env.eyeSmooth[1];

        if (planBPack) {
            auto &last = env.planBHistory;
            const bool reuse = isPlanBProj && frame.hasLiveCamPos &&
                last.matches(planBPack.compileToken, fc, (unsigned)res.worldColor.width,
                             (unsigned)res.worldColor.height, frame.settings.dimensionOverride);
            frame.reusingHistory = reuse;
            if (!reuse) {
                planBPack.persistentClearedMask = 0;
                planBPack.persistentPingFlipMask = 0;
            }
            std::memcpy(prevProj, reuse ? last.projection : proj, sizeof(prevProj));
            std::memcpy(prevMV, reuse ? last.modelView : mv, sizeof(prevMV));
            std::memcpy(prevCamPos, reuse ? last.camera : camPos, sizeof(prevCamPos));
            eu.upPosition[3] = planb::cloudPlane(reuse ? last.cloudBase : 192.f, camPos[1],
                                                frame.highestSectionTop);
        } else {
            std::memcpy(prevProj, env.hasPrevMatrices ? env.prevProj : proj, sizeof(prevProj));
            std::memcpy(prevMV, env.hasPrevMatrices ? env.prevModelView : mv, sizeof(prevMV));
            std::memcpy(prevCamPos, env.hasPrevMatrices ? env.prevCamPos : camPos, sizeof(prevCamPos));
            std::memcpy(env.prevProj, proj, sizeof(proj));
            std::memcpy(env.prevModelView, mv, sizeof(mv));
            std::memcpy(env.prevCamPos, camPos, sizeof(camPos));
            env.hasPrevMatrices = true;
        }
    }

    // 3. Physically consistent celestial vectors & sky/fog palette.
    const float sunAngle = planBPack ? planBSunAngle(worldTime) : static_cast<float>(std::fmod(worldTime / 24000.0, 1.0));
    const float theta = sunAngle * 6.28318530718f;
    float sunWorld[3] = { std::cos(theta), std::sin(theta), 0.28f };
    if (planBPack) planBSunWorld(sunAngle, planBPack.sunPathRotation, sunWorld);
    if (frame.vvActive && frame.hasLiveShadowDir && frame.settings.timeOverride == 0) {
        sunWorld[0] = frame.liveShadowDir[0];
        sunWorld[1] = frame.liveShadowDir[1];
        sunWorld[2] = frame.liveShadowDir[2];
    } else if (frame.vvActive && frame.hasLiveLightDir && frame.settings.timeOverride == 0) {
        sunWorld[0] = frame.liveLightDir[0];
        sunWorld[1] = frame.liveLightDir[1];
        sunWorld[2] = frame.liveLightDir[2];
    }
    normalize3(sunWorld, 0.38f, 0.80f, 0.46f);

    float sunView[3] = { sunWorld[0], sunWorld[1], sunWorld[2] };
    float upWorld[3] = { 0.0f, 1.0f, 0.0f };
    float upView[3] = { 0.0f, 1.0f, 0.0f };
    if (frame.hasLiveFullView) {
        const float colBasis[9] = {
            mv[0], mv[4], mv[8],
            mv[1], mv[5], mv[9],
            mv[2], mv[6], mv[10]
        };
        mulBasis3x3Vec3(colBasis, sunWorld, sunView);
        mulBasis3x3Vec3(colBasis, upWorld, upView);
        normalize3(sunView, sunWorld[0], sunWorld[1], sunWorld[2]);
        normalize3(upView, 0.0f, 1.0f, 0.0f);
    } else if (frame.hasLiveCamBasis) {
        mulBasis3x3Vec3(frame.liveCamBasis, sunWorld, sunView);
        mulBasis3x3Vec3(frame.liveCamBasis, upWorld, upView);
        normalize3(sunView, sunWorld[0], sunWorld[1], sunWorld[2]);
        normalize3(upView, 0.0f, 1.0f, 0.0f);
    }
    const float moonView[3] = { -sunView[0], -sunView[1], -sunView[2] };
    const bool isDay = (sunWorld[1] >= 0.0f);
    const float *shadowLight = isDay ? sunView : moonView;

    // Sky/fog colors smoothly transition across Day / Sunset / Night / Rain / Storm.
    const float dayAmt = std::clamp(sunWorld[1] * 2.2f + 0.15f, 0.0f, 1.0f);
    const float sunsetAmt = std::exp(-std::pow(sunWorld[1] * 5.2f, 2.0f));
    float skyR = lerpF(0.05f, 0.42f, dayAmt);
    float skyG = lerpF(0.07f, 0.66f, dayAmt);
    float skyB = lerpF(0.16f, 0.96f, dayAmt);
    skyR = lerpF(skyR, 0.86f, sunsetAmt * 0.55f);
    skyG = lerpF(skyG, 0.48f, sunsetAmt * 0.45f);
    skyB = lerpF(skyB, 0.32f, sunsetAmt * 0.55f);

    float fogR = lerpF(0.06f, 0.58f, dayAmt);
    float fogG = lerpF(0.08f, 0.74f, dayAmt);
    float fogB = lerpF(0.15f, 0.94f, dayAmt);
    fogR = lerpF(fogR, 0.94f, sunsetAmt * 0.55f);
    fogG = lerpF(fogG, 0.58f, sunsetAmt * 0.45f);
    fogB = lerpF(fogB, 0.40f, sunsetAmt * 0.50f);

    // Dimension override: 0=Auto (Overworld), 1=Overworld, 2=Nether, 3=End.
    if (frame.settings.dimensionOverride == 2) {
        skyR = 0.22f; skyG = 0.06f; skyB = 0.04f;
        fogR = 0.30f; fogG = 0.09f; fogB = 0.05f;
    } else if (frame.settings.dimensionOverride == 3) {
        skyR = 0.09f; skyG = 0.06f; skyB = 0.14f;
        fogR = 0.12f; fogG = 0.09f; fogB = 0.18f;
    }

    // Rain / Storm desaturation & darkening.
    const float stormDark = std::clamp(rain * 0.42f + thunder * 0.25f, 0.0f, 0.68f);
    skyR = lerpF(skyR, 0.24f, stormDark);
    skyG = lerpF(skyG, 0.28f, stormDark);
    skyB = lerpF(skyB, 0.34f, stormDark);
    fogR = lerpF(fogR, 0.30f, stormDark);
    fogG = lerpF(fogG, 0.34f, stormDark);
    fogB = lerpF(fogB, 0.40f, stormDark);

    if (planBPack && !frame.settings.timeOverride && !frame.settings.weatherOverride &&
        frame.settings.dimensionOverride <= 1 && frame.planBFog[3] == 1.f &&
        std::all_of(frame.planBFog, frame.planBFog + 3,
                    [](float x) { return x >= 0.f && x <= 1.f; })) {
        fogR = frame.planBFog[0];
        fogG = frame.planBFog[1];
        fogB = frame.planBFog[2];
    }

    // Populate [[buffer(0)]] MRTXFrameUniforms (exact 368 B ABI).
    fu.resolution[0] = w;
    fu.resolution[1] = h;
    fu.invResolution[0] = 1.0f / w;
    fu.invResolution[1] = 1.0f / h;
    fu.renderScale = frame.settings.renderScale;
    fu.frameTimeCounter = guaranteedTime;
    fu.frameIndex = fc;
    fu.nearPlane = nearZ;
    fu.farPlane = farZ;
    fu.isReversedZ = frame.isDepthReversed ? 1.0f : 0.0f;
    fu.skyColor[0] = skyR; fu.skyColor[1] = skyG; fu.skyColor[2] = skyB; fu.skyColor[3] = 1.0f;
    fu.fogColor[0] = fogR; fu.fogColor[1] = fogG; fu.fogColor[2] = fogB; fu.fogColor[3] = 1.0f;
    std::memcpy(fu.viewProj, proj, sizeof(fu.viewProj));
    std::memcpy(fu.invViewProj, projInv, sizeof(fu.invViewProj));
    std::memcpy(fu.cameraPosition, camPos, sizeof(fu.cameraPosition));
    fu.sunDirection[0] = sunView[0]; fu.sunDirection[1] = sunView[1]; fu.sunDirection[2] = sunView[2]; fu.sunDirection[3] = 0.0f;
    [[MRTXPackManager shared] fillCustomUniformParams:fu.customParams];

    // Populate [[buffer(1)]] MRTXExtendedUniforms (592 B live Iris state).
    std::memcpy(eu.gbufferProjection, proj, sizeof(proj));
    std::memcpy(eu.gbufferProjectionInverse, projInv, sizeof(projInv));
    std::memcpy(eu.gbufferModelView, mv, sizeof(mv));
    std::memcpy(eu.gbufferModelViewInverse, mvInv, sizeof(mvInv));
    std::memcpy(eu.gbufferPreviousProjection, prevProj, sizeof(prevProj));
    std::memcpy(eu.gbufferPreviousModelView, prevMV, sizeof(prevMV));
    std::memcpy(eu.cameraPosition, camPos, sizeof(camPos));
    std::memcpy(eu.previousCameraPosition, prevCamPos, sizeof(prevCamPos));
    if (planBPack) {
        planBCelestialView(sunWorld, mv, eu.sunPosition, eu.moonPosition, eu.shadowLightPosition);
        planb::unitSun(eu.sunPosition, fu.sunDirection);
    } else {
        for (int i=0; i<3; ++i) {
            eu.sunPosition[i] = sunView[i]*100.f;
            eu.moonPosition[i] = moonView[i]*100.f;
            eu.shadowLightPosition[i] = shadowLight[i]*100.f;
        }
    }
    eu.upPosition[0] = upView[0] * 100.0f; eu.upPosition[1] = upView[1] * 100.0f; eu.upPosition[2] = upView[2] * 100.0f;
    eu.skyColor[0] = skyR; eu.skyColor[1] = skyG; eu.skyColor[2] = skyB; eu.skyColor[3] = 1.0f;
    eu.fogColor[0] = fogR; eu.fogColor[1] = fogG; eu.fogColor[2] = fogB; eu.fogColor[3] = 1.0f;
    eu.eyeBrightness[0] = ((frame.vvActive || planBPack) && frame.hasLiveEyeBrightness) ? frame.liveEyeBlock : eyeSmooth[0];
    eu.eyeBrightness[1] = ((frame.vvActive || planBPack) && frame.hasLiveEyeBrightness) ? frame.liveEyeSky : eyeSmooth[1];
    eu.eyeBrightnessSmooth[0] = eyeSmooth[0];
    eu.eyeBrightnessSmooth[1] = eyeSmooth[1];
    eu.viewWidth = w;
    eu.viewHeight = h;
    eu.aspectRatio = aspect;
    eu.nearPlane = nearZ;
    eu.farPlane = farZ;
    eu.worldTime = worldTime;
    eu.sunAngle = sunAngle;
    eu.rainStrength = rain;
    eu.wetness = wetness;
    eu.thunderStrength = thunder;
    eu.isEyeInWater = planBPack && frame.eyeBelowFluid ? 1.f : 0.f;
    eu.nightVision = 0.0f;
    eu.blindness = 0.0f;
    eu.frameTimeCounter = guaranteedTime;
    eu.frameTime = dt;
    eu.frameCounter = fc;

    if (outShadowU) {
        if (frame.vvActive && frame.hasLiveShadowMat) {
            std::memcpy(outShadowU->shadowModelView, frame.liveShadowMV, sizeof(outShadowU->shadowModelView));
            std::memcpy(outShadowU->shadowModelViewInverse, frame.liveShadowMVInv, sizeof(outShadowU->shadowModelViewInverse));
            std::memcpy(outShadowU->shadowProjection, frame.liveShadowProj, sizeof(outShadowU->shadowProjection));
            std::memcpy(outShadowU->shadowProjectionInverse, frame.liveShadowProjInv, sizeof(outShadowU->shadowProjectionInverse));
        } else {
            planb::makeOrthoShadowMatrices(sunWorld, planBPack ? planb::shadowRadius(planBPack.shadowDistance) : 120.0f, *outShadowU);
            if (planBPack && frame.hasLiveCamPos)
                planb::snapShadowToTexels(*outShadowU, camPos, (unsigned)planBPack.shadowResolution);
        }
    }
}

static void notePlanBSubstitution(MRTXCompiledPack *pack, NSString *input, NSString *reason) {
    static uint64_t token = 0;
    static NSMutableDictionary<NSString *, NSString *> *seen;
    @synchronized (MRTXCompiledPack.class) {
        if (!seen || token != pack.compileToken) {
            token = pack.compileToken;
            seen = [NSMutableDictionary dictionary];
        }
        if ([seen[input] isEqualToString:reason]) return;
        seen[input] = reason;
        MRTXSessionLogAppend([NSString stringWithFormat:@"[BIND_FALLBACK %@] %@: %@", pack.info.packId, input, reason]);
    }
}

id<MTLTexture> resolvePackInputTexture(NSString *inputName,
                                       MRTXRenderResources *res,
                                       MRTXCompiledPack *pack,
                                       id<MTLTexture> __strong const *activeColortex,
                                       NSDictionary<NSString *, id<MTLTexture>> *passOutputs,
                                       BOOL useVVDepth,
                                       BOOL useVVShadow,
                                       BOOL usePlanBDepth, BOOL standardPack) {
    if (!inputName.length) return res.worldColor;
    // Named LUT / custom / lowered 3D textures resolved safely via LUT loader (never nil).
    if ([inputName hasPrefix:@"s3d_"] || [inputName hasPrefix:@"custom_"]) {
        NSUInteger prefix = [inputName hasPrefix:@"s3d_"] ? 4 : 7;
        NSString *sname = [inputName substringFromIndex:prefix];
        id<MTLTexture> lut = [[MRTXPackManager shared] resolveLUTForCompiledPack:pack samplerName:sname prefer3D:NO];
        if (!lut && standardPack) notePlanBSubstitution(pack, inputName, @"LUT unavailable, using native scene");
        return lut ?: res.worldColor;
    }
    NSString *lowIn = inputName.lowercaseString;
    if ([lowIn isEqualToString:@"noisetex"] || [lowIn isEqualToString:@"noise"]) {
        id<MTLTexture> lut = [[MRTXPackManager shared] resolveLUTForCompiledPack:pack samplerName:@"noisetex" prefer3D:NO];
        if (!lut || lut == pack.fallbackLUT2D) {
            lut = [[MRTXPackManager shared] resolveLUTForCompiledPack:pack samplerName:@"noise" prefer3D:NO];
        }
        if (lut && lut != pack.fallbackLUT2D) return lut;
        if (standardPack) notePlanBSubstitution(pack, inputName, res.noise256Tex ? @"Missing noise LUT, using generated noise" : @"Noise texture unavailable, using neutral input");
        return res.noise256Tex ?: res.shadowWhiteTex ?: res.worldColor;
    }
    // Bind VV cascade-0 R32Float copy when VV Shadow Bridge toggle is ON; otherwise safe unshadowed 1.0 white.
    if (standardPack) {
        const auto shadow = planb::shadowInput(lowIn.UTF8String ?: "");
        if (shadow == planb::ShadowInput::Depth) {
            if (!pack.casterMapsReady) return pack.neutralShadowDepth;
            return pack.casterDepthOpaque;
        }
        if (shadow == planb::ShadowInput::Color) {
            id<MTLTexture> live = [lowIn isEqualToString:@"shadowcolor1"] ? pack.casterColor1 : pack.casterColor0;
            if (pack.casterMapsReady && live) return live;
            if (pack.casterMapsReady) notePlanBSubstitution(pack, inputName, @"Caster does not write this shadow color, using white");
            return pack.neutralShadowColor;
        }
    }
    if ([lowIn isEqualToString:@"shadowtex0"] || [lowIn isEqualToString:@"shadowtex1"] ||
        [lowIn isEqualToString:@"shadow"] || [lowIn isEqualToString:@"watershadow"] ||
        [lowIn isEqualToString:@"shadowtex0hw"] || [lowIn isEqualToString:@"shadowtex1hw"]) {
        if (useVVShadow && res.vvShadowR32Tex) return res.vvShadowR32Tex;
        return res.shadowWhiteTex ?: res.worldColor;
    }
    if ([lowIn isEqualToString:@"shadowcolor0"] || [lowIn isEqualToString:@"shadowcolor1"] ||
        [lowIn isEqualToString:@"watershadowcolor"]) {
        return res.shadowWhiteTex ?: res.worldColor;
    }
    if ([lowIn isEqualToString:@"depthtex0"]) {
        if (useVVDepth) {
            if (res.vvPostWaterDepthTex) return res.vvPostWaterDepthTex;
            if (res.vvOpaqueDepthTex) return res.vvOpaqueDepthTex;
            return res.depthWhiteTex ?: res.worldColor;
        }
        if (usePlanBDepth && res.planBSyncedDepthTex) {
            return res.planBSyncedDepthTex;
        }
        return res.worldDepth;
    }
    // Always bind R32Float texture2d (VV opaqueDepth / Standard opaqueDepth / 1x1 depthWhiteTex).
    if ([lowIn isEqualToString:@"depthtex1"] || [lowIn isEqualToString:@"depthtex2"] ||
        [lowIn isEqualToString:@"dhdepthtex"] || [lowIn isEqualToString:@"dhdepthtex0"] ||
        [lowIn isEqualToString:@"dhdepthtex1"]) {
        if (useVVDepth && res.vvOpaqueDepthTex) return res.vvOpaqueDepthTex;
        return res.opaqueDepthTex ?: res.depthWhiteTex ?: res.worldColor;
    }

    // Named chained pass outputs (e.g. "colortex4_composite5") take priority over slot lookup.
    if ([lowIn rangeOfString:@"_"].location != NSNotFound) {
        id<MTLTexture> chained = passOutputs[inputName];
        if (chained) return chained;
    }

    // Canonical colortex0..colortex15 & legacy aliases ALWAYS read from activeColortex[]
    // (never from passOutputs, preventing MRT read/write ping-pong hazards).
    NSInteger cSlot = parseColortexSlotRuntime(inputName);
    if (cSlot >= 0 && cSlot < 16 && activeColortex[cSlot]) {
        return activeColortex[cSlot];
    }

    id<MTLTexture> direct = passOutputs[inputName];
    if (direct) return direct;
    if (standardPack) notePlanBSubstitution(pack, inputName, @"No active output for this sampler, using native scene fallback");

    // Native Metal fallback when slot wasn't seeded by synth G-buffer.
    if ([lowIn isEqualToString:@"colortex0"]) return res.worldColor;
    if ([lowIn isEqualToString:@"colortex1"]) return res.gbufNormalWaterTex ?: res.worldColor;
    if ([lowIn hasPrefix:@"depthtex"])  return res.opaqueDepthTex ?: res.depthWhiteTex ?: res.worldColor;
    return res.worldColor;
}

static inline id<MTLTexture> getPoolSlotTex(NSMutableArray *pool, NSInteger idx) {
    if (!pool || idx < 0 || idx >= 16 || (NSUInteger)idx >= pool.count) return nil;
    id obj = pool[(NSUInteger)idx];
    return (obj && obj != [NSNull null]) ? (id<MTLTexture>)obj : nil;
}

BOOL encodeClearColorTexture(id<MTLCommandBuffer> cmdBuf,
                             id<MTLTexture> target,
                             double r, double g, double b, double a,
                             NSString *label) {
    if (!cmdBuf || !target) return NO;
    MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
    rpd.colorAttachments[0].texture = target;
    rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
    rpd.colorAttachments[0].clearColor = MTLClearColorMake(r, g, b, a);
    rpd.colorAttachments[0].storeAction = MTLStoreActionStore;

    SEL encSel = @selector(renderCommandEncoderWithDescriptor:);
    IMP origEncImp = getOrigImp(cmdBuf, encSel);
    if (!origEncImp) return NO;
    id<MTLRenderCommandEncoder> enc =
        reinterpret_cast<id<MTLRenderCommandEncoder> (*)(id, SEL, MTLRenderPassDescriptor *)>(origEncImp)(cmdBuf, encSel, rpd);
    if (!enc) return NO;
    enc.label = label;
    [enc endEncoding];
    recordPassGraphDescriptor(rpd, label, nil, true, 0);
    return YES;
}

// Called before selecting direct or synthetic geometry. Both paths and all
// fullscreen stages must use the same declared-size software shadow inputs.
static BOOL preparePlanBShadowInputs(id<MTLCommandBuffer> cb, MRTXRenderResources *res, MRTXCompiledPack *pack) {
    // No stale shadow maps after a program switch, skipped replay or zero draws.
    pack.casterMapsReady = NO;
    if (!pack.usesShadowDepth && !pack.usesShadowColor) return YES;
    const NSUInteger size = pack.shadowResolution;
    auto valid = [&](id<MTLTexture> t) { return t && planb::validShadowSize(t.width, t.height, size); };
    if ((!pack.usesShadowDepth || valid(pack.neutralShadowDepth)) &&
        (!pack.usesShadowColor || valid(pack.neutralShadowColor))) return YES;
    if (!size || size > 16384) {
        MRTXFullReportError(@"planb_shadow", [NSString stringWithFormat:@"Invalid shadow resolution %lu", (unsigned long)size]);
        return NO;
    }
    // Both samplers are texture2d<float>. The same white RGBA allocation
    // supplies a depth of one in R and unit transmittance in all channels.
    MTLPixelFormat fmt = pack.usesShadowColor ? MTLPixelFormatRGBA8Unorm : MTLPixelFormatR16Float;
    id<MTLTexture> t = makePrivateTexture(res.device, size, size, fmt,
        MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead, @"MRTX_UnoccludedShadow");
    if (!valid(t) || !encodeClearColorTexture(cb, t, 1, 1, 1, 1, t.label)) {
        MRTXFullReportError(@"planb_shadow", [NSString stringWithFormat:@"Failed to initialize %lux%lu shadow input, skipping frame",
            (unsigned long)size, (unsigned long)size]);
        return NO;
    }
    if (pack.usesShadowDepth) pack.neutralShadowDepth = t;
    if (pack.usesShadowColor) pack.neutralShadowColor = t;
    MRTXSessionLogAppend([NSString stringWithFormat:@"[SHADOW_RESERVE %@] Initialized neutral %lux%lu depth=%d color=%d",
        pack.info.packId, (unsigned long)size, (unsigned long)size, pack.usesShadowDepth, pack.usesShadowColor]);
    return YES;
}

static constexpr uint32_t kMaxProbeCheckpoints = 64;

static void encodeProbeCheckpoint(id<MTLCommandBuffer> cmdBuf,
                                  id<MTLComputePipelineState> probePSO,
                                  id<MTLBuffer> probeBuf,
                                  NSMutableArray<NSDictionary *> *probeMeta,
                                  id<MTLTexture> tex,
                                  id<MTLTexture> depthTex,
                                  NSString *passId,
                                  NSString *targetName) {
    if (!cmdBuf || !probePSO || !probeBuf || !probeMeta || !tex || !depthTex) return;
    if ((tex.usage & MTLTextureUsageShaderRead) == 0) return;
    if ((depthTex.usage & MTLTextureUsageShaderRead) == 0) return;
    if (probeMeta.count >= kMaxProbeCheckpoints) return;

    uint32_t idx = static_cast<uint32_t>(probeMeta.count);
    id<MTLComputeCommandEncoder> ce = [cmdBuf computeCommandEncoder];
    if (!ce) return;
    ce.label = [NSString stringWithFormat:@"MRTX_Probe_%u_%@", idx, passId ?: @"pass"];
    [ce setComputePipelineState:probePSO];
    [ce setTexture:tex atIndex:0];
    [ce setTexture:depthTex atIndex:1];
    [ce setBuffer:probeBuf offset:0 atIndex:0];
    [ce setBytes:&idx length:sizeof(idx) atIndex:1];
    MTLSize grid = MTLSizeMake(1, 1, 1);
    MTLSize tgrp = MTLSizeMake(1, 1, 1);
    [ce dispatchThreads:grid threadsPerThreadgroup:tgrp];
    [ce endEncoding];

    [probeMeta addObject:@{
        @"idx": @(idx),
        @"passId": passId ?: @"pass",
        @"target": targetName ?: @"?",
        @"w": @(tex.width),
        @"h": @(tex.height),
        @"fmt": pixelFormatName(tex.pixelFormat)
    }];
}

static void encodeDepthProbe(id<MTLCommandBuffer> cmdBuf,
                             id<MTLComputePipelineState> pso,
                             id<MTLTexture> depthTex,
                             id<MTLBuffer> outBuf,
                             NSUInteger bufOffset,
                             NSString *label) {
    if (!cmdBuf || !pso || !depthTex || !outBuf) return;
    if ((depthTex.usage & MTLTextureUsageShaderRead) == 0) return;
    id<MTLComputeCommandEncoder> ce = [cmdBuf computeCommandEncoder];
    if (!ce) return;
    ce.label = label;
    [ce setComputePipelineState:pso];
    [ce setTexture:depthTex atIndex:0];
    [ce setBuffer:outBuf offset:bufOffset atIndex:0];
    [ce dispatchThreads:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
    [ce endEncoding];
}

static inline float mrtxPostCopyChannel(float v, float peak, float gain, bool softTM) {
    float c = std::isfinite(v) ? std::max(v, 0.0f) : 0.0f;
    float g = std::max(gain, 0.005f);
    c *= g;
    float p = std::max(peak, 0.0f) * g;
    if (softTM && p > 0.85f) {
        float tAces = std::clamp((p - 0.85f) / (2.0f - 0.85f), 0.0f, 1.0f);
        tAces = tAces * tAces * (3.0f - 2.0f * tAces);
        float aces = std::clamp((c * (2.51f * c + 0.03f)) / (c * (2.43f * c + 0.59f) + 0.14f), 0.0f, 1.0f);
        float mapped = c + (aces - c) * tAces;
        if (p > 20.0f) {
            float logC = std::pow(std::clamp(std::log2(1.0f + c) / std::max(std::log2(1.0f + p), 1.0f), 0.0f, 1.0f), 1.0f / 1.4f);
            float tLog = std::clamp((p - 20.0f) / (64.0f - 20.0f), 0.0f, 1.0f);
            tLog = tLog * tLog * (3.0f - 2.0f * tLog);
            mapped = mapped + (logC - mapped) * tLog;
        }
        c = mapped;
    }
    return std::clamp(c, 0.0f, 1.0f);
}

static inline int32_t lightmapModeFromString(NSString *s) {
    if ([s isEqualToString:@"gb"]) return 1;
    if ([s isEqualToString:@"ba"]) return 2;
    if ([s isEqualToString:@"a"])  return 3;
    return 0;
}

static inline int32_t normalEncodingModeFromString(NSString *s) {
    if ([s isEqualToString:@"world_01"]) return 1;
    if ([s isEqualToString:@"octahedral"]) return 2;
    if ([s isEqualToString:@"seus_spheremap"]) return 3;
    return 0;
}

static void encodeGenerateMipmapsSafe(id<MTLCommandBuffer> cmdBuf, id<MTLTexture> tex) {
    if (!cmdBuf || !tex || tex.mipmapLevelCount <= 1) return;
    id<MTLBlitCommandEncoder> blit = [cmdBuf blitCommandEncoder];
    if (!blit) return;
    blit.label = [NSString stringWithFormat:@"MRTX_GenMips_%@", tex.label ?: @"colortex"];
    [blit generateMipmapsForTexture:tex];
    [blit endEncoding];
}

static void generateReadMips(id<MTLCommandBuffer> cmdBuf, id<MTLTexture> __strong const *active,
                             uint32_t &dirty, uint32_t readMask) {
    uint32_t pending = dirty & readMask;
    if (!pending) return;
    for (int i = 0; i < 16; ++i) {
        if (pending & planb::slotBit(i)) encodeGenerateMipmapsSafe(cmdBuf, active[i]);
    }
    dirty &= ~pending;
}

static NSString *deviceModelString(void) {
    struct utsname u{};
    if (uname(&u) == 0 && u.machine[0] != '\0') {
        return [NSString stringWithUTF8String:u.machine] ?: @"unknown";
    }
    return @"unknown";
}

static void attachProbeReadbackHandler(id<MTLCommandBuffer> cmdBuf,
                                       id<MTLBuffer> probeBuf,
                                       id<MTLBuffer> depthProbeBuf,
                                       NSArray<NSDictionary *> *probeMeta,
                                       NSString *probeHeader,
                                       NSString *probePackLabel,
                                       NSString *probeProfileLabel,
                                       float gainSnapshot,
                                       bool tmSnapshot,
                                       bool isNativeSnap) {
    if (!cmdBuf || !probeBuf || probeMeta.count == 0) return;
    id<MTLBuffer> capturedBuf = probeBuf;
    id<MTLBuffer> capturedDepthBuf = depthProbeBuf;
    NSArray<NSDictionary *> *capturedMeta = [probeMeta copy];
    NSString *capturedHeader = [probeHeader copy] ?: @"";
    NSString *capturedPack = [probePackLabel copy] ?: @"?";
    NSString *capturedProfile = [probeProfileLabel copy] ?: @"Default";
    [cmdBuf addCompletedHandler:^(id<MTLCommandBuffer> cb) {
        dispatch_queue_t q = g_ioQueue;
        if (!q) return;
        MTLCommandBufferStatus st = cb.status;
        dispatch_async(q, ^{
            @autoreleasepool {
                if (st == MTLCommandBufferStatusError) {
                    MRTXFullReportError(@"gpu_probe", [NSString stringWithFormat:@"[PROBE %@/%@] GPU command buffer error!", capturedPack, capturedProfile]);
                    MRTXSessionLogAppend([NSString stringWithFormat:@"[PROBE %@/%@] GPU command buffer error!", capturedPack, capturedProfile]);
                    return;
                }
                NSMutableString *out = [NSMutableString stringWithString:capturedHeader];
                if (capturedDepthBuf && capturedDepthBuf.contents) {
                    const float *dp = static_cast<const float *>(capturedDepthBuf.contents);
                    if (dp[35] > 0.0f) {
                        [out appendFormat:@"[PLANB_MATERIAL] uvRaw=(%.0f,%.0f) uv=(%.6f,%.6f) lmRaw=(%.0f,%.0f) tintAO=(%.3f,%.3f,%.3f,%.3f) atlas(lod0,levels=%.0f)=(%.3f,%.3f,%.3f,%.3f) lm=(%.3f,%.3f,%.3f,%.3f) gpuMs=%.2f\n",
                             dp[16], dp[17], dp[32], dp[33], dp[18], dp[19], dp[20], dp[21], dp[22], dp[23],
                             dp[34], dp[24], dp[25], dp[26], dp[27], dp[28], dp[29], dp[30], dp[31],
                             (cb.GPUEndTime - cb.GPUStartTime) * 1000.0];
                    }
                    [out appendFormat:@"[DEPTH_PROBE %@/%@] WorldDepth(min=%.5f max=%.5f avg=%.5f sky=%.1f%% terr=%.1f%% zero=%.1f%%) OpaqueDepth(min=%.5f max=%.5f avg=%.5f sky=%.1f%% terr=%.1f%% zero=%.1f%%)\n",
                                      capturedPack, capturedProfile,
                                      dp[0], dp[1], dp[2], dp[3], dp[4], dp[5],
                                      dp[8], dp[9], dp[10], dp[11], dp[12], dp[13]];
                }
                const float *samples = static_cast<const float *>(capturedBuf.contents);
                if (samples) {
                    const float *previousC0 = nullptr;
                    NSString *previousPass = nil;
                    for (NSDictionary *m in capturedMeta) {
                        uint32_t idx = [m[@"idx"] unsignedIntValue];
                        NSString *pid = m[@"passId"];
                        NSString *tgt = m[@"target"];
                        NSUInteger w = [m[@"w"] unsignedIntegerValue];
                        NSUInteger h = [m[@"h"] unsignedIntegerValue];
                        NSString *fmt = m[@"fmt"] ?: @"?";
                        const float *p = samples + (idx * 7u * 4u);
                        const float avgR = p[0], avgG = p[1], avgB = p[2], avgA = p[3];
                        const float minR = p[4], minG = p[5], minB = p[6], minA = p[7];
                        const float maxR = p[8], maxG = p[9], maxB = p[10], maxA = p[11];
                        const float skyR = p[12], skyG = p[13], skyB = p[14], skyCnt = p[15];
                        const float terrR = p[16], terrG = p[17], terrB = p[18], terrCnt = p[19];
                        const int nanCnt = (int)p[20], infCnt = (int)p[21], negCnt = (int)p[22];
                        const float qTL = p[24], qTR = p[25], qBL = p[26], qBR = p[27];

                        const float minRGB = std::min(minR, std::min(minG, minB));
                        const float maxRGB = std::max(maxR, std::max(maxG, maxB));
                        const float skyMax = std::max(skyR, std::max(skyG, skyB));
                        const float terrMax = std::max(terrR, std::max(terrG, terrB));
                        const float qMax = std::max(std::max(qTL, qTR), std::max(qBL, qBR));
                        const float qMin = std::min(std::min(qTL, qTR), std::min(qBL, qBR));
                        const float avgLum = 0.2126f * avgR + 0.7152f * avgG + 0.0722f * avgB;
                        [out appendFormat:@"[LUMA] PASS %u %@ %@ avg=%.5f sky=%.5f terr=%.5f\n",
                             idx, pid, tgt, avgLum, planb::luma(p + 12), planb::luma(p + 16)];
                        if ([tgt hasSuffix:@":C0"]) {
                            const float *pixels = samples + (kMaxProbeCheckpoints * 7u + idx * 192u) * 4u;
                            if (previousC0) {
                                planb::TransferErrors err;
                                for (int j = 0; j < 192; ++j) err.add(previousC0 + j * 4, pixels + j * 4);
                                if (err.count) [out appendFormat:@"[C0_TRANSFER] %@->%@ n=%u MAE same=%.5f square=%.5f pow2.2=%.5f srgb=%.5f\n",
                                    previousPass, pid, err.count, err.same / err.count, err.square / err.count,
                                    err.gamma22 / err.count, err.srgb / err.count];
                            }
                            previousC0 = pixels;
                            previousPass = pid;
                        }

                        NSMutableArray<NSString *> *flags = [NSMutableArray array];
                        if (nanCnt > 0) [flags addObject:@"HAS_NAN"];
                        if (infCnt > 0) [flags addObject:@"HAS_INF"];
                        if (maxRGB < 0.002f) [flags addObject:@"ALL_BLACK"];
                        else {
                            if (terrCnt > 4.0f && terrMax < 0.002f) [flags addObject:@"TERRAIN_BLACK"];
                            if (skyCnt > 4.0f && skyMax < 0.002f) [flags addObject:@"SKY_BLACK"];
                        }
                        if (![pid isEqualToString:@"ss_shadow"] && ((minRGB > 0.99f && maxRGB > 0.995f) || avgLum > 0.98f)) [flags addObject:@"BLOWN_OUT"];
                        if (qMax > 0.05f && qMin < 0.002f) [flags addObject:@"QUAD_ANOMALY"];
                        if (maxA < 0.002f) [flags addObject:@"ALPHA_ZERO"];
                        if (flags.count == 0) [flags addObject:@"OK"];

                        [out appendFormat:@"[PROBE %@/%@] PASS %u %@ %@ (%lux%lu,%@) avgRGBA=(%.4f,%.4f,%.4f,%.4f) minRGB=%.4f maxRGB=%.4f minA=%.3f maxA=%.3f skyRGB=(%.3f,%.3f,%.3f) terrRGB=(%.3f,%.3f,%.3f) quadLuma=(%.3f,%.3f,%.3f,%.3f) nan=%d inf=%d neg=%d [FLAG: %@]\n",
                                          capturedPack, capturedProfile, idx, pid, tgt,
                                          (unsigned long)w, (unsigned long)h, fmt,
                                          avgR, avgG, avgB, avgA, minRGB, maxRGB, minA, maxA,
                                          skyR, skyG, skyB, terrR, terrG, terrB,
                                          qTL, qTR, qBL, qBR,
                                          nanCnt, infCnt, negCnt,
                                          [flags componentsJoinedByString:@"|"]];

                        if ([pid isEqualToString:@"vv_gbuffer_bridge"]) {
                            if ([tgt hasPrefix:@"o0:"]) {
                                [out appendFormat:@"[VV_BRIDGE_STATS %@/%@] unlitAlbedo %@ avg=(%.4f,%.4f,%.4f) minRGB=%.4f maxRGB=%.4f sky=(%.3f,%.3f,%.3f) terr=(%.3f,%.3f,%.3f)\n",
                                                  capturedPack, capturedProfile, tgt,
                                                  avgR, avgG, avgB, minRGB, maxRGB,
                                                  skyR, skyG, skyB, terrR, terrG, terrB];
                            } else if ([tgt hasPrefix:@"o1:"]) {
                                [out appendFormat:@"[VV_BRIDGE_STATS %@/%@] lightmap(bl,sl,emissive) %@ avg=(%.4f,%.4f,%.4f) minRGB=%.4f maxRGB=%.4f sky=(%.3f,%.3f,%.3f) terr=(%.3f,%.3f,%.3f)\n",
                                                  capturedPack, capturedProfile, tgt,
                                                  avgR, avgG, avgB, minRGB, maxRGB,
                                                  skyR, skyG, skyB, terrR, terrG, terrB];
                            } else if ([tgt hasPrefix:@"o2:"]) {
                                [out appendFormat:@"[VV_BRIDGE_STATS %@/%@] normals %@ avg=(%.4f,%.4f,%.4f) minRGB=%.4f maxRGB=%.4f terr=(%.3f,%.3f,%.3f)\n",
                                                  capturedPack, capturedProfile, tgt,
                                                  avgR, avgG, avgB, minRGB, maxRGB,
                                                  terrR, terrG, terrB];
                            } else if ([tgt hasPrefix:@"o3:"]) {
                                [out appendFormat:@"[VV_BRIDGE_STATS %@/%@] material(smooth,metal/wSL,matId) %@ avg=(%.4f,%.4f,%.4f) minRGB=%.4f maxRGB=%.4f terr=(%.3f,%.3f,%.3f)\n",
                                                  capturedPack, capturedProfile, tgt,
                                                  avgR, avgG, avgB, minRGB, maxRGB,
                                                  terrR, terrG, terrB];
                            }
                        }

                        if ([pid isEqualToString:@"final"]) {
                            float pAvgR = isNativeSnap ? std::clamp(avgR, 0.0f, 1.0f) : mrtxPostCopyChannel(avgR, maxRGB, gainSnapshot, tmSnapshot);
                            float pAvgG = isNativeSnap ? std::clamp(avgG, 0.0f, 1.0f) : mrtxPostCopyChannel(avgG, maxRGB, gainSnapshot, tmSnapshot);
                            float pAvgB = isNativeSnap ? std::clamp(avgB, 0.0f, 1.0f) : mrtxPostCopyChannel(avgB, maxRGB, gainSnapshot, tmSnapshot);
                            float pMin  = isNativeSnap ? std::clamp(minRGB, 0.0f, 1.0f) : mrtxPostCopyChannel(minRGB, maxRGB, gainSnapshot, tmSnapshot);
                            float pMax  = isNativeSnap ? std::clamp(maxRGB, 0.0f, 1.0f) : mrtxPostCopyChannel(maxRGB, maxRGB, gainSnapshot, tmSnapshot);
                            [out appendFormat:@"[POST_COPY %@/%@] gain=%.2f softTM=%d preRGB=(%.4f..%.4f, avg=%.4f,%.4f,%.4f) -> screenRGB=(%.4f..%.4f, avg=%.4f,%.4f,%.4f)\n",
                                              capturedPack, capturedProfile, gainSnapshot, tmSnapshot ? 1 : 0,
                                              minRGB, maxRGB, avgR, avgG, avgB,
                                              pMin, pMax, pAvgR, pAvgG, pAvgB];
                        }
                    }
                }
                MRTXSessionLogAppend(out);
            }
        });
    }];
}

// The RenderChunk stream has a 20-byte stride and no normal or tangent.
// Only stages that need a per-triangle basis use the indexed GPU pull path.
static bool triangleRange(const PlanBRecordedDraw &d, uint32_t (&info)[4]) {
    const NSUInteger bytes = d.indexType == MTLIndexTypeUInt32 ? 4u : 2u;
    const NSUInteger stride = d.route == planb::Route::Actor ? sizeof(PlanBActorVertex) : 20u;
    if (d.primitiveType != MTLPrimitiveTypeTriangle || !d.indexCount || d.indexCount % 3u ||
        d.indexBufferOffset % bytes || d.indexBufferOffset > d.indexBuffer.length ||
        d.indexCount > (d.indexBuffer.length - d.indexBufferOffset) / bytes ||
        d.baseVertex < INT32_MIN || d.baseVertex > INT32_MAX ||
        d.indexBufferOffset / 2 + d.indexCount * (bytes / 2) > UINT32_MAX ||
        d.vb1Offset % 4u || d.vb1Offset > d.vb1.length || d.vb1.length - d.vb1Offset < stride) return false;
    info[0] = static_cast<uint32_t>(d.indexBufferOffset / 2);
    info[1] = static_cast<uint32_t>(bytes / 2) | (uint32_t(d.poseCount) << 8);
    info[2] = static_cast<uint32_t>(d.baseVertex);
    info[3] = static_cast<uint32_t>((d.vb1.length - d.vb1Offset) / stride);
    return true;
}

// Standard has no Java eye-light uniform. Use the closest sampled
// RenderChunk vertex in the camera section or its immediate neighbours.
// Bound the CPU work and never synchronize private GPU resources.
static bool samplePlanBLight(const std::vector<PlanBRecordedDraw> &draws, const float position[3],
                             float &blockLight, float &skyLight) {
    float best = 16.f * 16.f;
    bool found = false;
    for (const auto &d : draws) {
        if ((d.route != planb::Route::Solid && d.route != planb::Route::Cutout) || d.vb0.storageMode != MTLStorageModeShared ||
            d.vb1.storageMode != MTLStorageModeShared || d.indexBuffer.storageMode != MTLStorageModeShared ||
            d.vb0Offset > d.vb0.length || d.vb0.length - d.vb0Offset < kPlanBVertMinBytes) continue;
        const auto *block = static_cast<const uint8_t *>(d.vb0.contents);
        if (!block) continue;
        float mv[16];
        std::memcpy(mv, block + d.vb0Offset + kPlanBVertOffMV, sizeof(mv));
        if (!planBIsFinite16(mv)) continue;
        float local[3];
        if (planBSectionPoint(mv, position, local) >= best) continue;
        uint32_t range[4];
        if (!triangleRange(d, range)) continue;
        const auto *indices = static_cast<const uint8_t *>(d.indexBuffer.contents);
        const auto *vertices = static_cast<const uint8_t *>(d.vb1.contents);
        if (!vertices || !indices) continue;
        for (NSUInteger i=0; i<d.indexCount; i += std::max<NSUInteger>(1, d.indexCount / 32)) {
            uint32_t ix = 0;
            std::memcpy(&ix, indices + d.indexBufferOffset + i * 2 * range[1], 2 * range[1]);
            if (!planb::vertexIndex(ix, int32_t(d.baseVertex), range[3], ix)) continue;
            const uint8_t *v = vertices + d.vb1Offset + 20u*ix;
            __fp16 p[3];
            uint16_t lm[2];
            std::memcpy(p, v, sizeof(p));
            std::memcpy(lm, v + 16, sizeof(lm));
            if (lm[0] > 15 || lm[1] > 15) continue;
            float distance = 0;
            for (int k=0; k<3; ++k) {
                const float delta = float(p[k]) - local[k];
                distance += delta * delta;
            }
            if (!(distance < best)) continue;
            best = distance;
            blockLight = 16.f * lm[0];
            skyLight = 16.f * lm[1];
            found = true;
        }
    }
    return found;
}

static bool planBSectionEye(const PlanBRecordedDraw &d, float eye[3]) {
    if (!d.vb0 || d.vb0.storageMode != MTLStorageModeShared ||
        d.vb0Offset > d.vb0.length || d.vb0.length-d.vb0Offset < kPlanBVertMinBytes) return false;
    const auto *data = static_cast<const uint8_t *>(d.vb0.contents);
    if (!data) return false;
    float mv[16], origin[3]{};
    std::memcpy(mv, data + d.vb0Offset + kPlanBVertOffMV, sizeof(mv));
    if (!planBIsFinite16(mv)) return false;
    planBSectionPoint(mv, origin, eye);
    return true;
}

static bool planBColumnHit(const PlanBRecordedDraw &d, const float eye[3], float &nearest) {
    // Only inspect camera-column sections and CPU-readable indexed triangles.
    if (eye[0] < 0 || eye[0] > 16 || eye[2] < 0 || eye[2] > 16 || eye[1] >= 16 ||
        d.vb1.storageMode != MTLStorageModeShared || d.indexBuffer.storageMode != MTLStorageModeShared)
        return false;
    uint32_t range[4];
    if (!triangleRange(d, range)) return false;
    const auto *indices = static_cast<const uint8_t *>(d.indexBuffer.contents);
    const auto *vertices = static_cast<const uint8_t *>(d.vb1.contents);
    if (!indices || !vertices) return false;
    const size_t width = (range[1] & 255u) * 2;
    const bool fluid = d.route == planb::Route::Water;
    bool hit = false;
    for (NSUInteger tri = 0; tri < d.indexCount; tri += 3) {
        float p[3][3], height;
        for (int j = 0; j < 3; ++j) {
            uint32_t i = 0;
            std::memcpy(&i, indices + d.indexBufferOffset + (tri+j)*width, width);
            if (!planb::vertexIndex(i, int32_t(d.baseVertex), range[3], i)) return false;
            __fp16 xyz[3];
            std::memcpy(xyz, vertices + d.vb1Offset + size_t(i)*20, sizeof(xyz));
            for (int k = 0; k < 3; ++k) p[j][k] = float(xyz[k]);
        }
        if (planb::surfaceAboveEye(eye, p, fluid, height) && height-eye[1] < nearest) {
            nearest = height-eye[1];
            hit = true;
            if (!fluid) break;
        }
    }
    return hit;
}

static void planBDaylight(id<MTLCommandBuffer> cb, MRTXRenderResources *res, uint64_t token,
                          const std::vector<PlanBRecordedDraw> &draws, ActiveWorldFrame &frame) {
    uint64_t serial;
    {
        std::lock_guard<std::mutex> lock(renderMutex());
        auto &env = envTracker();
        serial = ++env.solarSerial;
        if (env.solarPack != token) {
            env.solarPack = token;
            env.lastSolarTicks = -1.f;
            env.completedSolarSerial = 0;
        }
        if (env.completedSolarSerial && serial-env.completedSolarSerial <= 2) {
            frame.skyLuma = env.skyLuma;
            frame.lightmapLuma = env.lightmapLuma;
        }
    }
    if (!res.daylightPSO || !res.worldColor || !res.worldDepth) return;
    id<MTLTexture> lm = nil;
    for (const auto &d : draws)
        if (d.tex0.width == 16 && d.tex0.height == 16) { lm = d.tex0; break; }
    if (!lm) return;
    id<MTLBuffer> sample = [cb.device newBufferWithLength:sizeof(float)*2 options:MTLResourceStorageModeShared];
    if (!sample) return;
    id<MTLComputeCommandEncoder> ce = [cb computeCommandEncoder];
    if (!ce) return;
    ce.label = @"MRTX_Daylight";
    const uint32_t reversed = frame.isDepthReversed;
    [ce setComputePipelineState:res.daylightPSO];
    [ce setTexture:res.worldColor atIndex:0];
    [ce setTexture:res.worldDepth atIndex:1];
    [ce setTexture:lm atIndex:2];
    [ce setBuffer:sample offset:0 atIndex:0];
    [ce setBytes:&reversed length:sizeof(reversed) atIndex:1];
    [ce dispatchThreadgroups:MTLSizeMake(1,1,1) threadsPerThreadgroup:MTLSizeMake(64,1,1)];
    [ce endEncoding];
    [cb addCompletedHandler:^(id<MTLCommandBuffer> done) {
        if (done.status != MTLCommandBufferStatusCompleted) return;
        const float *v = static_cast<const float *>(sample.contents);
        std::lock_guard<std::mutex> lock(renderMutex());
        auto &env = envTracker();
        if (env.solarPack != token || serial <= env.completedSolarSerial) return;
        env.skyLuma = v[0];
        env.lightmapLuma = v[1];
        env.completedSolarSerial = serial;
    }];
}

BOOL executePackOnCommandBuffer(id<MTLCommandBuffer> cmdBuf,
                                id<MTLTexture> realDrawableColor,
                                const ActiveWorldFrame &frame,
                                MRTXCompiledPack *pack) {
    uint32_t planBSkippedNoTex = 0;
    std::vector<PlanBRecordedDraw> planBDraws = planBTakeRecordedDraws(&planBSkippedNoTex);
    std::vector<PlanBRecordedDraw> overlays;
    auto endWorld = std::remove_if(planBDraws.begin(), planBDraws.end(), [&](const PlanBRecordedDraw &d) {
        if (d.route != planb::Route::Overlay && d.route != planb::Route::Weather &&
            d.route != planb::Route::CutoutSprite) return false;
        if (d.route == planb::Route::Weather && frame.settings.weatherOverride == 1) return true;
        overlays.push_back(d);
        return true;
    });
    planBDraws.erase(endWorld, planBDraws.end());
    if (planBModeActive()) return NO;
    MRTXRenderResources *res = g_res;
    if (!cmdBuf || !realDrawableColor || !res || !pack || !pack.ready) return NO;

    if (![[MRTXPackManager shared] ensureTargetsForCompiledPack:pack
                                                       device:res.device
                                                        baseW:res.worldColor.width
                                                        baseH:res.worldColor.height
                                                  finalFormat:realDrawableColor.pixelFormat]) {
        return NO;
    }

    // One-time drawable + pack discovery header appended to session log on first active frame.
    if (!g_sessionDrawableLogged && g_ioQueue) {
        g_sessionDrawableLogged = true;
        NSString *fmtStr = pixelFormatName(realDrawableColor.pixelFormat);
        NSUInteger dw = realDrawableColor.width;
        NSUInteger dh = realDrawableColor.height;
        NSUInteger rw = res.worldColor.width;
        NSUInteger rh = res.worldColor.height;
        dispatch_async(g_ioQueue, ^{
            NSArray<MRTXPackInfo *> *packs = [[MRTXPackManager shared] availablePacks];
            NSMutableArray<NSString *> *pids = [NSMutableArray arrayWithCapacity:packs.count];
            for (MRTXPackInfo *pi in packs) [pids addObject:pi.packId ?: @"?"];
            MRTXSessionLogAppend([NSString stringWithFormat:
                @"[%@] [DISPLAY] drawable=%lux%lu fmt=%@ worldTarget=%lux%lu packs(%lu)=[%@]",
                [NSDate date], (unsigned long)dw, (unsigned long)dh, fmtStr,
                (unsigned long)rw, (unsigned long)rh, (unsigned long)pids.count,
                pids.count ? [pids componentsJoinedByString:@", "] : @"none"]);
        });
    }

    // Decide whether to run the automatic 1-frame deep GPU pixel readback probe.
    const BOOL manualNow = manualProbeRequested().exchange(false, std::memory_order_acq_rel);
    const char *snapReasonRaw = snapshotReasonAtomic().exchange(nullptr, std::memory_order_acq_rel);
    const char *snapReason = snapReasonRaw ? snapReasonRaw : (manualNow ? "manual_dump" : "pack_load");
    const BOOL runProbe = (res.probePSO != nil &&
                           (manualNow || (pack.compileToken != 0 && pack.compileToken != g_lastProbedCompileToken)));
    id<MTLBuffer> probeBuf = nil;
    id<MTLBuffer> depthProbeBuf = nil;
    NSMutableArray<NSDictionary *> *probeMeta = nil;
    NSMutableString *probeHeader = nil;
    NSString *probePackLabel = pack.info.packId ?: @"?";
    NSString *probeProfileLabel = [[MRTXPackManager shared] activeProfileName] ?: @"Default";
    if (runProbe) {
        g_lastProbedCompileToken = pack.compileToken;
        NSUInteger bufLen = static_cast<NSUInteger>(kMaxProbeCheckpoints) * (7u + 192u) * sizeof(float) * 4u;
        probeBuf = [res.device newBufferWithLength:bufLen options:MTLResourceStorageModeShared];
        depthProbeBuf = [res.device newBufferWithLength:9u * sizeof(float) * 4u options:MTLResourceStorageModeShared];
        if (probeBuf) {
            std::memset(probeBuf.contents, 0, bufLen);
            if (depthProbeBuf) std::memset(depthProbeBuf.contents, 0, depthProbeBuf.length);
            probeMeta = [NSMutableArray array];
            probeHeader = [NSMutableString string];
        }
        {
            std::lock_guard<std::mutex> lock(passGraphMutex());
            passGraphTag() = fromNSString([NSString stringWithFormat:@"%@/%@", probePackLabel, probeProfileLabel]);
        }
        passGraphArmed().store(true, std::memory_order_release);
        if (!g_vvProbeAutoArmed) {
            g_vvProbeAutoArmed = true;
            vvProbeArmed().store(true, std::memory_order_release);
        }
    }

    // If a converted pack's final pass failed to compile (e.g. skippedPassCount > 0 && !hasFinalPass),
    // fall back cleanly to presenting Bedrock's live scene color instead of showing magenta/black garbage.
    if (!pack.hasFinalPass && pack.skippedPassCount > 0) {
        if (res.quadCopyPSO && res.worldColor) {
            metalrtx::PostProcessUniforms copyU{};
            encodeFullscreenPass(cmdBuf, realDrawableColor, res.quadCopyPSO,
                                 res.worldColor, nil, nil,
                                 res.linearSampler, nil, copyU, @"MRTX_MissingFinalFallback");
            return YES;
        }
        return NO;
    }

    // Populate [[buffer(0)]] MRTXFrameUniforms (368 B), [[buffer(1)]] MRTXExtendedUniforms (592 B),
    // and [[buffer(2)]] MRTXShadowUniforms (256 B) so all passes share consistent sun/camera/shadow state.
    metalrtx::MRTXFrameUniforms fu{};
    metalrtx::MRTXExtendedUniforms eu{};
    metalrtx::MRTXShadowUniforms shu{};
    MRTXCompiledPack *planBPack = (!frame.vvActive && pack.isUniversalPack) ? pack : nil;
    if (planBPack && !preparePlanBShadowInputs(cmdBuf, res, planBPack)) return NO;
    ActiveWorldFrame lightingFrame = frame;
    if (planBPack) {
        for (const auto &d : overlays) lightingFrame.weatherDraws += d.route == planb::Route::Weather;
        float surface = INFINITY;
        for (const auto &d : planBDraws) {
            float eye[3];
            if (d.route == planb::Route::Solid && planBSectionEye(d, eye))
                lightingFrame.highestSectionTop = std::max(lightingFrame.highestSectionTop, 16.f-eye[1]);
            if (d.route == planb::Route::Water && planBSectionEye(d, eye))
                planBColumnHit(d, eye, surface);
        }
        if (std::isfinite(surface)) {
            lightingFrame.fluidDistance = surface;
            // An ocean above a solid cave ceiling is not a submerged eye.
            lightingFrame.eyeBelowFluid = true;
            for (const auto &d : planBDraws) {
                float eye[3];
                if (d.route == planb::Route::Solid && planBSectionEye(d, eye) &&
                    -eye[1] < surface && planBColumnHit(d, eye, surface)) {
                    lightingFrame.eyeBelowFluid = false;
                    break;
                }
            }
        }
        planBDaylight(cmdBuf, res, planBPack.compileToken, planBDraws, lightingFrame);
    }
    const float origin[3] = {};
    const bool measuredLight = planBPack && samplePlanBLight(planBDraws, origin,
        lightingFrame.liveEyeBlock, lightingFrame.liveEyeSky);
    if (planBPack) lightingFrame.hasLiveEyeBrightness = measuredLight;
    populateFrameAndExtendedUniforms(lightingFrame, res, planBPack, fu, eu, &shu);
    // Actor vertices have skin UV and tint but no lightmap attribute.
    // Reuse the terrain estimator at the actor, never the player's torch.
    if (planBPack) for (auto &d : planBDraws) {
        if (d.route != planb::Route::Actor) continue;
        const auto *mvp = reinterpret_cast<const float *>(
            static_cast<const uint8_t *>(d.vb0.contents) + d.vb0Offset + kActorMVP);
        float forward[16], mv[16];
        if (planBActorMatrices(mvp, eu.gbufferProjectionInverse, frame.isDepthReversed, forward, mv))
            samplePlanBLight(planBDraws, mv+12, d.actorLight[0], d.actorLight[1]);
    }

    const BOOL useVVBridge = (frame.vvActive && res.vvGbufBridgePSO != nil &&
                              res.vvGbufC0 != nil && res.vvGbufC1 != nil &&
                              res.vvGbufC2 != nil && res.vvOpaqueDepthTex != nil &&
                              res.vvMCEntityZeroTex != nil);
    id<MTLTexture> probeDepthTex =
        (useVVBridge && res.vvPostWaterDepthRaw && (res.vvPostWaterDepthRaw.usage & MTLTextureUsageShaderRead) != 0)
        ? res.vvPostWaterDepthRaw
        : ((useVVBridge && res.vvOpaqueDepthRaw && (res.vvOpaqueDepthRaw.usage & MTLTextureUsageShaderRead) != 0)
            ? res.vvOpaqueDepthRaw
            : res.worldDepth);
    id<MTLTexture> opaqueProbeTex = (useVVBridge && res.vvOpaqueDepthTex)
        ? res.vvOpaqueDepthTex : res.opaqueDepthTex;

    // For native packs (e.g. MetalRTX_Cinema) running in VV mode, seed worldColor from live VV albedo.
    const BOOL isNativePack = [pack.info.packType isEqualToString:@"native_metal"];
    if (frame.vvActive && !pack.needsSynthGBuffer && res.vvGbufC1 && res.quadCopyPSO && res.worldColor &&
        (res.vvGbufC1.usage & MTLTextureUsageShaderRead) != 0) {
        metalrtx::PostProcessUniforms seedU{};
        encodeFullscreenPass(cmdBuf, res.worldColor, res.quadCopyPSO,
                             res.vvGbufC1, nil, nil,
                             res.linearSampler, nil, seedU, @"MRTX_VVSeedWorldColor");
    }

    if (probeBuf) {
        if (depthProbeBuf) {
            encodeDepthProbe(cmdBuf, res.depthProbePSO, probeDepthTex, depthProbeBuf, 0, @"MRTX_DepthProbe_World");
            if (!planBPack.gbuffersTerrainPass) encodeDepthProbe(cmdBuf, res.texDepthProbePSO, opaqueProbeTex, depthProbeBuf, 2u * sizeof(float) * 4u, @"MRTX_DepthProbe_Opaque");
        }
        encodeProbeCheckpoint(cmdBuf, res.probePSO, probeBuf, probeMeta,
                              (frame.vvActive && res.vvGbufC1) ? res.vvGbufC1 : res.worldColor,
                              probeDepthTex, @"worldColor", frame.vvActive ? @"VVAlbedoInput" : @"BedrockInput");
    }

    // Initialize 16-slot lazy ping-pong read state (colortex0..colortex15).
    id<MTLTexture> activeColortex[16] = {};
    bool pingFlip[16] = {};
    for (int i = 0; i < 16; ++i) {
        activeColortex[i] = getPoolSlotTex(pack.colortexPingA, i);
    }

    MRTXGBufferContract *gc = pack.info.gbufferContract;
    const NSInteger scSlot  = (gc && gc.sceneColorSlot >= 0 && gc.sceneColorSlot < 16) ? gc.sceneColorSlot : 0;
    const NSInteger lmSlot  = (gc && gc.lightmapSlot >= 0 && gc.lightmapSlot < 16) ? gc.lightmapSlot : 1;
    const NSInteger nrmSlot = (gc && gc.normalSlot >= 0 && gc.normalSlot < 16) ? gc.normalSlot : 2;
    const NSInteger matSlot = (gc && gc.materialSlot >= 0 && gc.materialSlot < 16) ? gc.materialSlot : -1;

    const BOOL useVVShadowNow = (useVVBridge && frame.settings.vvShadowBridgeEnabled &&
                                 res.vvShadowR32Tex != nil);
    const BOOL useUniversalGBuffer = (!useVVBridge &&
                                      pack.isUniversalPack &&
                                      pack.hasCompiledGBuffers &&
                                      pack.gbuffersTerrainPass != nil &&
                                      pack.gbuffersTerrainPass.pipelineState != nil);
    BOOL planBDepthSynced = NO;
    BOOL didUniversalReplay = NO;
    uint32_t univWrittenMask = 0;
    uint32_t snapUnivTerrain = 0;
    uint32_t snapUnivCutout = 0;
    uint32_t snapUnivWater = 0;
    const BOOL useMetalFX = (frame.isScaledDown && frame.settings.useMetalFXSpatial &&
                             res.spatialScaler != nil && res.postOut != nil);
    NSMutableDictionary<NSString *, id<MTLTexture>> *outputs = [NSMutableDictionary dictionary];
    SEL encSel = @selector(renderCommandEncoderWithDescriptor:);
    IMP origEncImp = getOrigImp(cmdBuf, encSel);
    if (!origEncImp) return NO;

    id<MTLTexture> finalSourceTex = nil;
    bool fusedPresentation = false;
    uint32_t dirtyMips = 0;
    const uint32_t mipMask = pack.mipmappedColortexMask | pack.colortexMipmapsMask;
    auto encodeStage = [&](planb::Stage phase) -> BOOL {
        const bool replay = phase != planb::Stage::All;
        const bool deferred = phase == planb::Stage::Deferred;
        id<MTLTexture> postDepth = deferred ? res.planBDepthTex : probeDepthTex;
        if (deferred && probeBuf) {
            if (depthProbeBuf)
                encodeDepthProbe(cmdBuf, res.texDepthProbePSO, res.opaqueDepthTex, depthProbeBuf,
                                 2u * sizeof(float) * 4u, @"MRTX_DepthProbe_Opaque");
            if (activeColortex[0])
                encodeProbeCheckpoint(cmdBuf, res.probePSO, probeBuf, probeMeta,
                                      activeColortex[0], postDepth, @"univ_gbuffer", @"o0:C0");
        }
        if (replay && frame.settings.gbufDebugView >= 1 && frame.settings.gbufDebugView <= 6 &&
            res.gbufDebugViewPSO) return YES;
        auto postFu = fu;
        auto postEu = eu;
        if (replay || (planBPack && planBDepthSynced)) {
            // Fullscreen UVs have a top-left origin. Leave the geometry matrices intact for P10.
            planBPostProjection(postEu.gbufferProjection, postEu.gbufferProjectionInverse, postEu.gbufferPreviousProjection);
            std::memcpy(postFu.viewProj, postEu.gbufferProjection, sizeof(postFu.viewProj));
            std::memcpy(postFu.invViewProj, postEu.gbufferProjectionInverse, sizeof(postFu.invViewProj));
            if (deferred || planBDepthSynced) postFu.isReversedZ = 0.0f;
        }
        for (MRTXCompiledPass *cp in pack.passes) {
            if (!cp.pipelineState) {
                MRTXFullReportError(@"pack_pass", [NSString stringWithFormat:@"%@ skipped, pipeline unavailable", cp.name]);
                continue;
            }
            // Defensive guard: never execute geometry/shadow passes inside the fullscreen post loop.
            if ([cp.stage isEqualToString:@"shadow"] || [cp.stage isEqualToString:@"gbuffers"]) continue;
            if (cp.vertexLayout.length && ![cp.vertexLayout isEqualToString:@"fullscreen"]) continue;
            if (replay) {
                const auto stage = cp.isFinal ? planb::Stage::Composite :
                    ([cp.stage isEqualToString:@"deferred"] ? planb::Stage::Deferred :
                    ([cp.stage isEqualToString:@"begin"] || [cp.stage isEqualToString:@"prepare"]
                        ? planb::Stage::BeforeTerrain : planb::Stage::Composite));
                if (stage != phase) continue;
                if (!cp.baseLevelOnly)
                    generateReadMips(cmdBuf, activeColortex, dirtyMips, mipMask & cp.readMask);
            }

            MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
            id<MTLTexture> primaryTarget = nil;
            NSInteger writtenSlots[16];
            id<MTLTexture> writtenTexList[16] = {};
            NSString *writtenLabelList[16] = {};
            int writtenCount = 0;

            if (cp.isMRT) {
                NSArray<NSNumber *> *slots = cp.mrtColorSlots ?: @[@0];
                NSUInteger targetIdx = 0;
                for (NSNumber *slNum in slots) {
                    NSInteger attSlot = [slNum integerValue];
                    if (attSlot < 0 || attSlot >= 8) {
                        MRTXFullReportError(@"pack_pass", [NSString stringWithFormat:@"%@ invalid MRT slot %@", cp.name, slNum]);
                        return NO;
                    }
                    NSInteger ctxIdx = attSlot;
                    if (targetIdx < cp.outputTargets.count) {
                        NSInteger parsed = parseColortexSlotRuntime(cp.outputTargets[targetIdx]);
                        if (parsed >= 0 && parsed < 16) ctxIdx = parsed;
                    }
                    // pingFlip[ctxIdx] == false -> read PingA, write PingB; true -> read PingB, write PingA.
                    id<MTLTexture> writeTex = pingFlip[ctxIdx]
                        ? getPoolSlotTex(pack.colortexPingA, ctxIdx)
                        : getPoolSlotTex(pack.colortexPingB, ctxIdx);
                    if (!writeTex) {
                        MRTXFullReportError(@"pack_pass", [NSString stringWithFormat:@"%@ missing MRT target %ld", cp.name, (long)ctxIdx]);
                        return NO;
                    }
                    rpd.colorAttachments[attSlot].texture = writeTex;
                    rpd.colorAttachments[attSlot].loadAction =
                        replay && (cp.blendedMask & planb::slotBit((int)ctxIdx)) ? MTLLoadActionLoad : MTLLoadActionDontCare;
                    rpd.colorAttachments[attSlot].storeAction = MTLStoreActionStore;
                    if (!primaryTarget) primaryTarget = writeTex;
                    if (writtenCount < 16) {
                        writtenSlots[writtenCount] = ctxIdx;
                        writtenTexList[writtenCount] = writeTex;
                        if (probeBuf) writtenLabelList[writtenCount] = [NSString stringWithFormat:@"o%lu:C%ld", (unsigned long)targetIdx, (long)ctxIdx];
                        writtenCount++;
                    }
                    targetIdx++;
                }
                if (!primaryTarget) {
                    MRTXFullReportError(@"pack_pass", [NSString stringWithFormat:@"%@ missing MRT outputs", cp.name]);
                    return NO;
                }
            } else {
                BOOL directToPostOut = (cp.isFinal && useMetalFX && cp.outputPixelFormat == res.postOut.pixelFormat);
                NSInteger singleCtx = (!cp.isFinal && cp.outputTargets.count == 1)
                    ? parseColortexSlotRuntime(cp.outputTargets.firstObject)
                    : -1;
                if (cp.fusedPresent && replay && !frame.isScaledDown && !probeBuf &&
                    cp.outputPixelFormat == realDrawableColor.pixelFormat) {
                    primaryTarget = realDrawableColor;
                } else if (directToPostOut) {
                    primaryTarget = res.postOut;
                } else if (!cp.isFinal && !cp.transientOutput && singleCtx >= 0 && singleCtx < 16 && !isNativePack) {
                    id<MTLTexture> writeTex = pingFlip[singleCtx]
                        ? getPoolSlotTex(pack.colortexPingA, singleCtx)
                        : getPoolSlotTex(pack.colortexPingB, singleCtx);
                    if (writeTex && writeTex.pixelFormat == cp.outputPixelFormat) {
                        primaryTarget = writeTex;
                        writtenSlots[writtenCount] = singleCtx;
                        writtenTexList[writtenCount] = writeTex;
                        if (probeBuf) writtenLabelList[writtenCount] = [NSString stringWithFormat:@"o0:C%ld", (long)singleCtx];
                        writtenCount++;
                    } else {
                        primaryTarget = cp.renderTargetTex;
                    }
                } else {
                    primaryTarget = cp.renderTargetTex;
                }
                if (!primaryTarget) {
                    MRTXFullReportError(@"pack_pass", [NSString stringWithFormat:@"%@ missing output texture", cp.name]);
                    return NO;
                }
                rpd.colorAttachments[0].texture = primaryTarget;
                rpd.colorAttachments[0].loadAction =
                    replay && (cp.blendedMask & planb::slotBit((int)singleCtx)) ? MTLLoadActionLoad : MTLLoadActionDontCare;
                rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
                if (writtenCount == 0) {
                    writtenSlots[0] = -1;
                    writtenTexList[0] = primaryTarget;
                    if (probeBuf) writtenLabelList[0] = [NSString stringWithFormat:@"o0:%@", cp.outputTargets.firstObject ?: cp.outputName];
                    writtenCount = 1;
                }
            }

            id<MTLRenderCommandEncoder> enc =
                reinterpret_cast<id<MTLRenderCommandEncoder> (*)(id, SEL, MTLRenderPassDescriptor *)>(origEncImp)(cmdBuf, encSel, rpd);
            if (!enc) return NO;
            enc.label = [NSString stringWithFormat:@"MRTX_Pack_%@", cp.name];
            [enc setRenderPipelineState:cp.pipelineState];

            NSUInteger texIdx = 0;
            BOOL hasRWHazard = NO;
            NSMutableArray<NSString *> *boundDesc = probeHeader ? [NSMutableArray array] : nil;
            for (NSString *inName in cp.inputNames) {
                if (!inName.length) { ++texIdx; continue; }
                const auto depth = replay ? planb::depthSource(inName.lowercaseString.UTF8String ?: "", phase)
                                          : planb::DepthSource::None;
                id<MTLTexture> inTex = depth == planb::DepthSource::Replay ? res.planBDepthTex :
                    depth == planb::DepthSource::Synced ? res.planBDepthTex :
                    resolvePackInputTexture(inName, res, pack, activeColortex, outputs,
                                            useVVBridge, useVVShadowNow && res.vvShadowR32Tex != nil,
                                            planBDepthSynced || (replay && phase != planb::Stage::BeforeTerrain),
                                            planBPack != nil);
                if (!inTex) {
                    MRTXFullReportError(@"pack_bind", [NSString stringWithFormat:@"%@ missing t%lu %@", cp.name, (unsigned long)texIdx, inName]);
                    [enc endEncoding];
                    return NO;
                }
                {
                    [enc setFragmentTexture:inTex atIndex:texIdx];
                    const void *inPtr = (__bridge const void *)inTex;
                    for (int wi = 0; wi < writtenCount; ++wi) {
                        if (writtenTexList[wi] && (__bridge const void *)writtenTexList[wi] == inPtr) {
                            hasRWHazard = YES;
                            break;
                        }
                    }
                }
                if (boundDesc) {
                    [boundDesc addObject:[NSString stringWithFormat:@"t%lu:%@=%@(%lux%lu,%@,m%lu)",
                                          (unsigned long)texIdx, inName,
                                          inTex.label ?: @"nil",
                                          (unsigned long)inTex.width, (unsigned long)inTex.height,
                                          shortFmtName(inTex.pixelFormat),
                                          (unsigned long)inTex.mipmapLevelCount]];
                }
                texIdx++;
            }
            if (probeHeader && boundDesc) {
                NSMutableArray<NSString *> *outDesc = [NSMutableArray arrayWithCapacity:(NSUInteger)writtenCount];
                for (int wi = 0; wi < writtenCount; ++wi) {
                    id<MTLTexture> wt = writtenTexList[wi];
                    [outDesc addObject:[NSString stringWithFormat:@"%@=%@(%lux%lu,%@)",
                                        writtenLabelList[wi] ?: @"o?",
                                        wt.label ?: @"nil",
                                        (unsigned long)wt.width, (unsigned long)wt.height,
                                        shortFmtName(wt.pixelFormat)]];
                }
                [probeHeader appendFormat:@"  [BIND %@] out=[%@] <- [%@]%@\n",
                                          cp.name,
                                          [outDesc componentsJoinedByString:@", "],
                                          [boundDesc componentsJoinedByString:@", "],
                                          hasRWHazard ? @" [HAZARD_RW_SAME_TEX]" : @""];
            }
            if (replay && hasRWHazard) {
                MRTXFullReportError(@"planb_bind", [NSString stringWithFormat:@"%@ reads an active output texture", cp.name]);
                [enc endEncoding];
                return NO;
            }
            id<MTLSamplerState> linear = replay && !cp.baseLevelOnly && (mipMask & cp.readMask) ? res.packMipLinear : res.linearSampler;
            if (linear) [enc setFragmentSamplerState:linear atIndex:0];
            if (res.nearestSampler) [enc setFragmentSamplerState:res.nearestSampler atIndex:1];
            [enc setFragmentBytes:&postFu length:sizeof(postFu) atIndex:0];
            [enc setFragmentBytes:&postEu length:sizeof(postEu) atIndex:1];
            [enc setFragmentBytes:&shu length:sizeof(shu) atIndex:2];
            if (cp.fusedPresent) {
                const float controls[2] = {frame.settings.packExposureGain, frame.settings.packSoftTonemap ? 1.f : 0.f};
                [enc setFragmentBytes:controls length:sizeof(controls) atIndex:3];
                fusedPresentation = true;
            }
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [enc endEncoding];
            recordPassGraphDescriptor(rpd, enc.label, nil, true, 1);

            if (replay && cp.transientOutput && cp.outputTargets.count == 1) {
                NSInteger slot = parseColortexSlotRuntime(cp.outputTargets.firstObject);
                if (slot < 0 || slot >= 16) return NO;
                activeColortex[slot] = primaryTarget;
                outputs[cp.outputName] = primaryTarget;
            }
            uint32_t written = 0;
            for (int i = 0; i < writtenCount; ++i) {
                const int slot = (int)writtenSlots[i];
                const uint32_t bit = planb::slotBit(slot);
                id<MTLTexture> wt = writtenTexList[i];
                if (bit && wt) {
                    written |= bit;
                    if (!replay) {
                        activeColortex[slot] = wt;
                        pingFlip[slot] = !pingFlip[slot];
                        outputs[[NSString stringWithFormat:@"colortex%d_%@", slot, cp.name]] = wt;
                        if (pack.mipmappedColortexMask & bit) encodeGenerateMipmapsSafe(cmdBuf, wt);
                    }
                }
                if (probeBuf && wt) {
                    encodeProbeCheckpoint(cmdBuf, res.probePSO, probeBuf, probeMeta,
                                          wt, postDepth, cp.name, writtenLabelList[i] ?: @"o?");
                }
            }
            if (replay) {
                const uint32_t flips = planb::flipsAfterPass(written, cp.flipBuffersMask, cp.noFlipMask);
                for (int slot = 0; slot < 16; ++slot) {
                    if (!(flips & planb::slotBit(slot))) continue;
                    pingFlip[slot] = !pingFlip[slot];
                    activeColortex[slot] = getPoolSlotTex(pingFlip[slot] ? pack.colortexPingB : pack.colortexPingA, slot);
                    if (!activeColortex[slot]) return NO;
                }
                dirtyMips |= flips;
            }
            if (!replay || parseColortexSlotRuntime(cp.outputName) < 0)
                outputs[cp.outputName] = primaryTarget;
            if (cp.isFinal) {
                finalSourceTex = primaryTarget;
            }
        }
        return YES;
    };

    if (useUniversalGBuffer) {
        if (pack.lastDimensionId != frame.settings.dimensionOverride) {
            pack.persistentClearedMask = 0;
            pack.persistentPingFlipMask = 0;
            pack.lastDimensionId = frame.settings.dimensionOverride;
        }
        uint32_t univTerrainCount = 0;
        uint32_t univWaterCount = 0;
        // Java gtexture supplies encoded texels. An sRGB Metal sampler would decode
        // them before the pack's material code. Keep Bedrock's texture unchanged.
        id<MTLTexture> sourceAtlas = nil;
        id<MTLTexture> packAtlas = nil;
        MTLPixelFormat firstOpaqueFormat = MTLPixelFormatInvalid;
        for (PlanBRecordedDraw &d : planBDraws) {
            if (!d.tex1) continue;
            if (d.tex1 != sourceAtlas) {
                sourceAtlas = d.tex1;
                packAtlas = sourceAtlas;
                MTLPixelFormat fmt = sourceAtlas.pixelFormat;
                if (fmt == MTLPixelFormatRGBA8Unorm_sRGB || fmt == MTLPixelFormatBGRA8Unorm_sRGB) {
                    MTLPixelFormat raw = fmt == MTLPixelFormatRGBA8Unorm_sRGB
                        ? MTLPixelFormatRGBA8Unorm : MTLPixelFormatBGRA8Unorm;
                    packAtlas = [sourceAtlas newTextureViewWithPixelFormat:raw] ?: sourceAtlas;
                }
            }
            if (d.route == planb::Route::Solid && firstOpaqueFormat == MTLPixelFormatInvalid)
                firstOpaqueFormat = sourceAtlas.pixelFormat;
            d.tex1 = packAtlas;
        }
        if (runProbe) {
            bool loggedOpaque = false;
            unsigned solid = 0, actors = 0, water = 0, sprites = 0;
            for (const auto &d : overlays) sprites += d.route == planb::Route::CutoutSprite;
            unsigned sampled = 0;
            for (const PlanBRecordedDraw &d : planBDraws) {
                if (!d.vb0 || !d.vb1 || !d.indexBuffer || !d.tex1 || d.indexCount == 0) continue;
                if (d.route == planb::Route::Cutout) ++snapUnivCutout;
                solid += d.route == planb::Route::Solid;
                actors += d.route == planb::Route::Actor;
                water += d.route == planb::Route::Water;
                const unsigned route = unsigned(d.route);
                if (route <= unsigned(planb::Route::Water) && !(sampled & (1u << route)) &&
                    d.indexBuffer.storageMode == MTLStorageModeShared && d.vb1.storageMode == MTLStorageModeShared) {
                    uint32_t range[4], ix = 0;
                    if (triangleRange(d, range) && d.indexBuffer.contents && d.vb1.contents) {
                        std::memcpy(&ix, static_cast<const uint8_t *>(d.indexBuffer.contents) + d.indexBufferOffset,
                                    2 * (range[1] & 255u));
                        if (planb::vertexIndex(ix, int32_t(d.baseVertex), range[3], ix)) {
                            uint16_t uv[4];
                            std::memcpy(uv, static_cast<const uint8_t *>(d.vb1.contents) +
                                        d.vb1Offset + 20u * size_t(ix) + 12, sizeof(uv));
                            [probeHeader appendFormat:@"[PLANB_LAYER] route=%u atlas=%@ uvRaw=(%u,%u) block=%u sky=%u\n",
                                route, d.tex1.label ?: @"unlabeled", unsigned(uv[0]), unsigned(uv[1]),
                                unsigned(uv[2]), unsigned(uv[3])];
                            sampled |= 1u << route;
                        }
                    }
                }
                if (!loggedOpaque && d.route == planb::Route::Solid) {
                    loggedOpaque = true;
                    uint32_t info[4];
                    if (depthProbeBuf && res.materialProbePSO && d.tex0.width == 16 && d.tex0.height == 16 &&
                        triangleRange(d, info)) {
                        id<MTLComputeCommandEncoder> ce = [cmdBuf computeCommandEncoder];
                        ce.label = @"MRTX_RenderChunkProbe";
                        [ce setComputePipelineState:res.materialProbePSO];
                        [ce setBuffer:d.vb1 offset:d.vb1Offset atIndex:0];
                        [ce setBuffer:d.indexBuffer offset:0 atIndex:1];
                        [ce setBytes:info length:sizeof(info) atIndex:2];
                        [ce setBuffer:depthProbeBuf offset:0 atIndex:3];
                        [ce setTexture:d.tex1 atIndex:0];
                        [ce setTexture:d.tex0 atIndex:1];
                        [ce dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
                        [ce endEncoding];
                    }
                    float sunUp = 0.0f;
                    for (int i = 0; i < 3; ++i) sunUp += eu.sunPosition[i] * eu.upPosition[i] * 0.0001f;
                    MRTXFullReportAppend([NSString stringWithFormat:
                        @"[PLANB_INPUTS] frame=%u sunPath=%.2f sunDotUp=%.4f atlas=%lu->%lu lightmap=%@ (%lux%lu) worldReverse=%d near=%.6f far=%.2f\n",
                        fu.frameIndex, pack.sunPathRotation, sunUp,
                        (unsigned long)firstOpaqueFormat, (unsigned long)d.tex1.pixelFormat,
                        d.tex0 ? pixelFormatName(d.tex0.pixelFormat) : @"missing",
                        (unsigned long)d.tex0.width, (unsigned long)d.tex0.height,
                        frame.isDepthReversed ? 1 : 0, eu.nearPlane, eu.farPlane]);
                }
            }
            [probeHeader appendFormat:@"[PLANB_ENV] camera=%@ pos=(%.4f,%.4f,%.4f) previous=(%.4f,%.4f,%.4f) eye=%@ eyeRaw=(%.0f,%.0f) smooth=(%.0f,%.0f) frameTime=%.4f counter=%.4f\n",
                frame.sectionRelative ? @"section-relative" : (frame.hasLiveCamPos ? @"absolute" : @"fallback"),
                eu.cameraPosition[0], eu.cameraPosition[1], eu.cameraPosition[2],
                eu.previousCameraPosition[0], eu.previousCameraPosition[1], eu.previousCameraPosition[2],
                measuredLight ? @"nearby-vertex" : @"estimate", eu.eyeBrightness[0], eu.eyeBrightness[1],
                eu.eyeBrightnessSmooth[0], eu.eyeBrightnessSmooth[1], eu.frameTime, eu.frameTimeCounter];
            [probeHeader appendFormat:@"[PLANB_TEMPORAL] reuse=%d serial=%u persistent=0x%x sideB=0x%x cloudBase=%.2f sectionTop=%.2f waterDistance=%.3f submerged=%d\n",
                int(lightingFrame.reusingHistory), eu.frameCounter, unsigned(pack.persistentClearedMask),
                unsigned(pack.persistentPingFlipMask), eu.upPosition[3], lightingFrame.highestSectionTop,
                lightingFrame.fluidDistance, int(lightingFrame.eyeBelowFluid)];
            [probeHeader appendFormat:@"[PLANB_REPLAY] solid=%u cutout=%u sprites=%u actors=%u water=%u clouds=%u sky=%u weather=%u variant=%d trianglePull=%d timeSource=%s disc=%.1f stars=%.1f skyLuma=%.3f lightmap=%.3f sunView=(%.3f,%.3f,%.3f) frameMs=%.2f fps=%.1f MetalFX=%@\n",
                solid, snapUnivCutout, sprites, actors, water, frame.cloudDraws, frame.domeDraws, lightingFrame.weatherDraws,
                pack.gbuffersTerrainCutoutPass.pipelineState != nil, pack.gbuffersTerrainPass.trianglePull,
                lightingFrame.timeSource, frame.discTicks, frame.starTicks, lightingFrame.skyLuma, lightingFrame.lightmapLuma,
                fu.sunDirection[0], fu.sunDirection[1], fu.sunDirection[2], eu.frameTime * 1000.0f,
                eu.frameTime > 0 ? 1.0f / eu.frameTime : 0.0f, res.planBScalerStatus ?: @"off"];
        }
        didUniversalReplay = encodeUniversalGBufferReplay(cmdBuf, pack, fu, eu, shu,
                                                          planBDraws, activeColortex, pingFlip,
                                                        encodeStage, dirtyMips, probeBuf != nil, frame.settings.gbufDebugView,
                                                          &univWrittenMask,
                                                          &univTerrainCount, &univWaterCount,
                                                          &planBDepthSynced);
        if (!didUniversalReplay || !planBDepthSynced) {
            if (runProbe) MRTXFullReportAppend(@"[PLANB_DEPTH] replay or sync unavailable, using native scene\n");
            return NO;
        }
        if (probeHeader) [probeHeader appendFormat:@"[PLANB_SHADOW] ortho radius=%.1f map=%lu depth=%@ color=%@ persistent=0x%04x written=0x%04x\n",
            planb::shadowRadius(pack.shadowDistance), (unsigned long)pack.shadowResolution,
            (pack.casterMapsReady ? pack.casterDepthOpaque : pack.neutralShadowDepth).label ?: @"unused",
            (pack.casterMapsReady && pack.casterColor0 ? pack.casterColor0 : pack.neutralShadowColor).label ?: @"unused",
            (unsigned)pack.persistentColortexMask, univWrittenMask];
        snapUnivTerrain = univTerrainCount;
        snapUnivWater = univWaterCount;
        planBDraws.clear();
        univMaybeEmitGBufTelemetry(didUniversalReplay ? true : false,
                                   univTerrainCount, univWaterCount,
                                   planBSkippedNoTex,
                                   planBDepthSynced ? true : false,
                                   pack.persistentColortexMask);
        probeDepthTex = res.planBDepthTex;
    } else if (pack.needsSynthGBuffer) {
        planBDraws.erase(std::remove_if(planBDraws.begin(), planBDraws.end(),
            [](const PlanBRecordedDraw &d) { return d.route == planb::Route::Actor; }), planBDraws.end());
        metalrtx::MRTXSynthGBufferUniforms su{};
        su.texelSizeX = 1.0f / static_cast<float>(std::max<NSUInteger>(res.worldColor.width, 1));
        su.texelSizeY = 1.0f / static_cast<float>(std::max<NSUInteger>(res.worldColor.height, 1));
        su.isDepthReversed = frame.isDepthReversed ? 1.0f : 0.0f;
        su.nearPlane = eu.nearPlane;
        su.farPlane = eu.farPlane;
        const float dayFactor = std::clamp(std::sin(eu.sunAngle * 6.2831853f) * 2.0f + 0.35f, 0.0f, 1.0f);
        const float rainAtten = 1.0f - std::clamp(eu.rainStrength * 0.35f, 0.0f, 0.5f);
        su.skyLightLevel = std::clamp(lerpF(0.28f, 0.95f, dayFactor) * rainAtten, 0.15f, 1.0f);
        su.blockLightLevel = 0.12f;
        su.ssShadowsEnabled = frame.settings.ssShadowsEnabled ? 1.0f : 0.0f;
        su.sunViewX = fu.sunDirection[0];
        su.sunViewY = fu.sunDirection[1];
        su.sunViewZ = fu.sunDirection[2];
        su.lightmapChannelsMode = lightmapModeFromString(gc ? gc.lightmapChannels : @"rg");
        int32_t normMode = normalEncodingModeFromString(gc ? gc.normalEncoding : @"view_01");
        su.normalEncodingMode = normMode;
        su.dimensionId = (frame.settings.dimensionOverride == 2) ? -1 : ((frame.settings.dimensionOverride == 3) ? 1 : 0);

        if (!useVVBridge && frame.settings.ssShadowsEnabled && !isNativePack) {
            encodeSynthShadow(cmdBuf, su);
            if (probeBuf && res.ssShadowTex) {
                encodeProbeCheckpoint(cmdBuf, res.probePSO, probeBuf, probeMeta,
                                      res.ssShadowTex, probeDepthTex, @"ss_shadow", @"SSShadowHalf");
            }
        }

        id<MTLTexture> tScene = getPoolSlotTex(pack.colortexPingA, scSlot);
        id<MTLTexture> tLM    = (lmSlot != scSlot) ? getPoolSlotTex(pack.colortexPingA, lmSlot) : nil;
        id<MTLTexture> tNorm  = (nrmSlot != scSlot && nrmSlot != lmSlot) ? getPoolSlotTex(pack.colortexPingA, nrmSlot) : nil;
        id<MTLTexture> tMat   = (matSlot >= 0 && matSlot != scSlot && matSlot != lmSlot && matSlot != nrmSlot)
            ? getPoolSlotTex(pack.colortexPingA, matSlot) : nil;
        if (tScene) {
            if (useVVBridge) {
                encodeVVGBufferBridge(cmdBuf, su, eu.gbufferModelView, frame.vvExpGain, tScene, tLM, tNorm, tMat);
            } else {
                id<MTLTexture> targets[4] = {tScene, tLM, tNorm, tMat};
                if (!planBResolveTargets(res, targets) || !encodeSynthGBuffer(cmdBuf, su, eu, targets)) {
                    MRTXFullReportError(@"planb_synth", @"G-buffer initialization failed. Skipping pack frame.");
                    return NO;
                }
                const bool planBCamLive = (std::strcmp(frame.projSrc, "planB") == 0 &&
                                           frame.hasLiveMatrices &&
                                           (frame.hasLiveFullView || frame.hasLiveCamBasis));
                uint32_t opCount = 0, atCount = 0, trCount = 0;
                bool didPlanBReplay = false;
                if (!isNativePack && planBCamLive && !planBDraws.empty() && !frame.isDepthReversed) {
                    didPlanBReplay = encodePlanBGBufferReplay(cmdBuf, su, planBDraws,
                                                              targets[0], targets[1], targets[2], targets[3],
                                                              &opCount, &atCount, &trCount,
                                                              &planBDepthSynced) ? true : false;
                    if (!didPlanBReplay)
                        notePlanBSubstitution(pack, @"fallback geometry", @"Replay failed, preserving the initialized synth buffers");
                } else if (frame.isDepthReversed && !planBDraws.empty()) {
                    notePlanBSubstitution(pack, @"fallback geometry", @"Native reversed-Z draw cannot use the forward fallback PSO, using native depth and synthetic attributes");
                }
                planBDraws.clear();
                if (planBDepthSynced) probeDepthTex = res.planBSyncedDepthTex;
                if (!isNativePack) {
                    planBMaybeEmitGBufTelemetry(didPlanBReplay, opCount, atCount, trCount,
                                                planBSkippedNoTex, planBDepthSynced ? true : false);
                }
            }
            NSString *bridgeTag = useVVBridge ? @"vv_gbuffer_bridge" : (planBDepthSynced ? @"planb_gbuffer" : @"synth_gbuffer");
            // Invariant: pingFlip[slot] == false means activeColortex[slot] is PingA (read) and write goes to PingB.
            activeColortex[scSlot] = tScene; pingFlip[scSlot] = false;
            if (tLM)   { activeColortex[lmSlot]  = tLM;   pingFlip[lmSlot]  = false; }
            if (tNorm) { activeColortex[nrmSlot] = tNorm; pingFlip[nrmSlot] = false; }
            if (tMat)  { activeColortex[matSlot] = tMat;  pingFlip[matSlot] = false; }
            if (probeBuf) {
                id<MTLTexture> pDepth = (planBDepthSynced && res.planBSyncedDepthTex) ? res.planBSyncedDepthTex : probeDepthTex;
                encodeProbeCheckpoint(cmdBuf, res.probePSO, probeBuf, probeMeta, tScene, pDepth,
                                      bridgeTag, [NSString stringWithFormat:@"o0:C%ld(scene)", (long)scSlot]);
                if (tLM) encodeProbeCheckpoint(cmdBuf, res.probePSO, probeBuf, probeMeta, tLM, pDepth,
                                               bridgeTag, [NSString stringWithFormat:@"o1:C%ld(lm)", (long)lmSlot]);
                if (tNorm) encodeProbeCheckpoint(cmdBuf, res.probePSO, probeBuf, probeMeta, tNorm, pDepth,
                                                 bridgeTag, [NSString stringWithFormat:@"o2:C%ld(norm)", (long)nrmSlot]);
                if (tMat) encodeProbeCheckpoint(cmdBuf, res.probePSO, probeBuf, probeMeta, tMat, pDepth,
                                                bridgeTag, [NSString stringWithFormat:@"o3:C%ld(mat)", (long)matSlot]);
            }
        }
    } else {
        // Preserve MetalRTX_Cinema v2.1.0 normal+water layout in colortex1.
        encodeGbufNormalWater(cmdBuf, frame);
        activeColortex[0] = res.worldColor;
        activeColortex[1] = res.gbufNormalWaterTex;
        if (probeBuf) {
            encodeProbeCheckpoint(cmdBuf, res.probePSO, probeBuf, probeMeta,
                                  res.gbufNormalWaterTex, probeDepthTex, @"gbufNormalWater", @"C1");
        }
    }
    planBDraws.clear();

    if (!isNativePack && !useUniversalGBuffer) {
        if (pack.lastDimensionId != frame.settings.dimensionOverride) {
            pack.persistentClearedMask = 0;
            pack.persistentPingFlipMask = 0;
            pack.lastDimensionId = frame.settings.dimensionOverride;
        }
        metalrtx::PostProcessUniforms rawSeedU{};
        for (int i = 0; i < 16; ++i) {
            if (pack.needsSynthGBuffer && (i == scSlot || i == lmSlot || i == nrmSlot || i == matSlot)) continue;
            uint32_t bit = (1u << (uint32_t)i);
            if ((pack.referencedColortexMask & bit) == 0) continue;
            id<MTLTexture> ctA = getPoolSlotTex(pack.colortexPingA, i);
            id<MTLTexture> ctB = getPoolSlotTex(pack.colortexPingB, i);
            if (!ctA) continue;
            const BOOL isPersistent = ((pack.persistentColortexMask & bit) != 0);
            if (isPersistent) {
                // Honor colortexN.clear = false in both VV and Standard Bedrock modes:
                // clear once on pack load/resize/dimension change, then preserve ping-pong state.
                if ((pack.persistentClearedMask & bit) == 0) {
                    MTLClearColor cc = [pack colortexClearColorAtSlot:i];
                    encodeClearColorTexture(cmdBuf, ctA, cc.red, cc.green, cc.blue, cc.alpha,
                                            [NSString stringWithFormat:@"MRTX_ClearOnce_C%d", i]);
                    if (ctB) {
                        encodeClearColorTexture(cmdBuf, ctB, cc.red, cc.green, cc.blue, cc.alpha,
                                                [NSString stringWithFormat:@"MRTX_ClearOnceB_C%d", i]);
                    }
                    pack.persistentClearedMask |= bit;
                    pack.persistentPingFlipMask = static_cast<uint16_t>(pack.persistentPingFlipMask & ~(1u << (uint32_t)i));
                }
                const bool flip = ((pack.persistentPingFlipMask >> (uint32_t)i) & 1u) != 0;
                pingFlip[i] = flip;
                activeColortex[i] = (flip && ctB) ? ctB : ctA;
            } else if (!useVVBridge && (pack.seedColorMask & bit) != 0 && (univWrittenMask & bit) == 0 && res.worldColor) {
                id<MTLRenderPipelineState> copy = planBSeedCopy(res, ctA.pixelFormat);
                if (!copy) return NO;
                if (!encodeFullscreenPass(cmdBuf, ctA, copy,
                                     res.worldColor, nil, nil,
                                     res.linearSampler, nil, rawSeedU,
                                     [NSString stringWithFormat:@"MRTX_SeedLive_C%d", i])) {
                    MRTXFullReportError(@"planb_seed", [NSString stringWithFormat:@"C%d seed encoder unavailable", i]);
                    return NO;
                }
                activeColortex[i] = ctA;
                pingFlip[i] = false;
                if ((pack.mipmappedColortexMask & bit) != 0) encodeGenerateMipmapsSafe(cmdBuf, ctA);
                if (probeBuf) {
                    encodeProbeCheckpoint(cmdBuf, res.probePSO, probeBuf, probeMeta, ctA, probeDepthTex,
                                          @"seedLive", [NSString stringWithFormat:@"C%d", i]);
                }
            } else {
                MTLClearColor cc = [pack colortexClearColorAtSlot:i];
                const double clearAlpha = useVVBridge ? cc.alpha : ((cc.alpha == 0.0 && cc.red == 0.0 && cc.green == 0.0 && cc.blue == 0.0) ? 1.0 : cc.alpha);
                encodeClearColorTexture(cmdBuf, ctA, cc.red, cc.green, cc.blue, clearAlpha,
                                        [NSString stringWithFormat:@"MRTX_Clear_C%d", i]);
                activeColortex[i] = ctA;
                pingFlip[i] = false;
            }
        }
    }

    if (probeHeader) {
        const float mvDet = eu.gbufferModelView[0] * (eu.gbufferModelView[5] * eu.gbufferModelView[10] - eu.gbufferModelView[6] * eu.gbufferModelView[9]) -
                            eu.gbufferModelView[1] * (eu.gbufferModelView[4] * eu.gbufferModelView[10] - eu.gbufferModelView[6] * eu.gbufferModelView[8]) +
                            eu.gbufferModelView[2] * (eu.gbufferModelView[4] * eu.gbufferModelView[9] - eu.gbufferModelView[5] * eu.gbufferModelView[8]);
        const bool isPlanBCam = (std::strcmp(frame.projSrc, "planB") == 0);
        const BOOL projFallback = isPlanBCam
            ? !(frame.hasLiveMatrices && eu.gbufferProjection[0] > 0.1f && eu.gbufferProjection[0] < 8.0f)
            : !(frame.hasLiveMatrices && eu.gbufferProjection[0] > 0.35f && eu.gbufferProjection[0] < 4.0f);
        const BOOL mvFallback = (frame.vvActive || isPlanBCam)
            ? !(frame.hasLiveFullView || frame.hasLiveCamBasis)
            : (!frame.hasLiveCamBasis || (std::fabs(eu.gbufferModelView[0] - 1.0f) < 1e-4f && std::fabs(eu.gbufferModelView[1]) < 1e-4f));
        const float liveFovDeg = (eu.gbufferProjection[5] > 0.05f)
            ? (2.0f * std::atan(1.0f / eu.gbufferProjection[5]) * (180.0f / 3.14159265358979323846f))
            : 0.0f;
        [probeHeader appendFormat:@"\n[%@] [SNAPSHOT reason=%s] pack=%@ profile=%@ shadersEnabled=%d planBMode=%d gbufDebugView=%d metalFX=%d renderScale=%.2f drawableRes=(%lux%lu) scaledRes=(%lux%lu) hookedDraws=%llu frameHooked=%u skippedDraws=%llu skippedNoTex=%u univReplay=%d terrain=%u(cutout=%u) water=%u depthSync=%d\n",
                                  [NSDate date], snapReason,
                                  probePackLabel, probeProfileLabel,
                                  frame.settings.shadersEnabled ? 1 : 0,
                                  planBModeAtomic().load(std::memory_order_relaxed),
                                  frame.settings.gbufDebugView,
                                  frame.settings.useMetalFXSpatial ? 1 : 0,
                                  frame.settings.renderScale,
                                  (unsigned long)realDrawableColor.width, (unsigned long)realDrawableColor.height,
                                  (unsigned long)res.worldColor.width, (unsigned long)res.worldColor.height,
                                  (unsigned long long)planBHookedDraws().load(std::memory_order_relaxed),
                                  planBLastFrameHookedDraws().load(std::memory_order_relaxed),
                                  (unsigned long long)planBSkippedDraws().load(std::memory_order_relaxed),
                                  planBSkippedNoTex,
                                  didUniversalReplay ? 1 : 0,
                                  snapUnivTerrain, snapUnivCutout, snapUnivWater,
                                  planBDepthSynced ? 1 : 0];
        [probeHeader appendFormat:@"[%@] [UNIFORMS_FULL %@/%@] frame=%u res=(%.0f,%.0f) drawableRes=(%lux%lu) renderScale=%.2f metalFX=%d fastMath=%d ssShadows=%d vvBridge=%d vvShadows=%d vvShadowMatLive=%d shadowSrc=%s@0x%x vvCamLive=%d vvCamStale=%u vvExpGain=%.2f vvSkipOn=%d skippedP=%u skippedD=%u waterPreserved=%u passes=(p06=%u,p07=%u,p08=%u,p42=%u,p43=%u) dim=%d packExp=%.2f softTM=%d worldTime=%.0f sunAngle=%.4f sunPos=(%.2f,%.2f,%.2f) upPos=(%.2f,%.2f,%.2f) camPos=(%.1f,%.1f,%.1f) eyeB=(%.0f,%.0f) rain=%.2f wet=%.2f projDiag=(%.3f,%.3f,%.3f,%.3f) fov=%.1f projSrc=%s@0x%x projFallback=%d mvDet=%.3f mvSrc=%s mvFallback=%d persistMask=0x%04x gbufContract=(scene=%ld,norm=%ld,lm=%ld,mat=%ld)\n",
                                  [NSDate date], probePackLabel, probeProfileLabel,
                                  eu.frameCounter,
                                  fu.resolution[0], fu.resolution[1],
                                  (unsigned long)realDrawableColor.width, (unsigned long)realDrawableColor.height,
                                  frame.settings.renderScale,
                                  frame.settings.useMetalFXSpatial ? 1 : 0,
                                  pack.fastMathUsed ? 1 : 0,
                                  frame.settings.ssShadowsEnabled ? 1 : 0,
                                  useVVBridge ? 1 : 0,
                                  useVVShadowNow ? 1 : 0,
                                  (useVVBridge && frame.hasLiveShadowMat) ? 1 : 0,
                                  frame.shadowSrc, frame.shadowOffset,
                                  frame.hasLiveCamPos ? 1 : 0,
                                  frame.vvCamStaleFrames,
                                  useVVBridge ? frame.vvExpGain : 1.0f,
                                  frame.settings.skipRedundantVVPasses ? 1 : 0,
                                  frame.vvSkippedPasses, frame.vvSkippedDraws, frame.vvWaterPreserved,
                                  frame.vvP06Count, frame.vvP07Count, frame.vvP08Count, frame.vvP42Count, frame.vvP43Count,
                                  frame.settings.dimensionOverride,
                                  frame.settings.packExposureGain,
                                  frame.settings.packSoftTonemap ? 1 : 0,
                                  eu.worldTime, eu.sunAngle,
                                  eu.sunPosition[0], eu.sunPosition[1], eu.sunPosition[2],
                                  eu.upPosition[0], eu.upPosition[1], eu.upPosition[2],
                                  eu.cameraPosition[0], eu.cameraPosition[1], eu.cameraPosition[2],
                                  eu.eyeBrightnessSmooth[0], eu.eyeBrightnessSmooth[1],
                                  eu.rainStrength, eu.wetness,
                                  eu.gbufferProjection[0], eu.gbufferProjection[5], eu.gbufferProjection[10], eu.gbufferProjection[14],
                                  frame.projFovDeg > 0.0f ? frame.projFovDeg : liveFovDeg,
                                  frame.projSrc, frame.projOffset,
                                  projFallback ? 1 : 0, mvDet, frame.mvSrc, mvFallback ? 1 : 0,
                                  pack.persistentColortexMask,
                                  (long)scSlot, (long)nrmSlot, (long)lmSlot, (long)matSlot];
        NSMutableString *cpLine = [NSMutableString stringWithString:@"  customParams[0..15]=["];
        for (int ci = 0; ci < 16; ++ci) {
            [cpLine appendFormat:@"%@%.3f", (ci > 0 ? @", " : @""), fu.customParams[ci]];
        }
        [cpLine appendString:@"]\n"];
        [probeHeader appendString:cpLine];
    }


    // Rebuilt packs write the selected material input into C0. Legacy packs show raw slots or linearized
    // depthtex0 directly to the final post-process output (before MetalFX upscale / hand / HUD).
    const int gbufDbgMode = frame.settings.gbufDebugView;
    if (gbufDbgMode >= 1 && gbufDbgMode <= 6 && res.gbufDebugViewPSO) {
        id<MTLTexture> dbgColorTex = nil;
        if (gbufDbgMode == 6) {
            dbgColorTex = pack.casterMapsReady ? pack.casterDepthOpaque : res.shadowWhiteTex;
        } else if (gbufDbgMode <= 4) {
            const int dbgSlot = didUniversalReplay && pack.gbuffersTerrainPass.materialView
                ? 0 : gbufDbgMode - 1;
            dbgColorTex = activeColortex[dbgSlot] ?: getPoolSlotTex(pack.colortexPingA, dbgSlot);
        }
        id<MTLTexture> dbgDepthTex = didUniversalReplay ? res.planBDepthTex : (planBDepthSynced && res.planBSyncedDepthTex) ? res.planBSyncedDepthTex : probeDepthTex;
        if (gbufDbgMode != 5 || dbgDepthTex != nil) {
            metalrtx::PostProcessUniforms dbgU{};
            dbgU.exposure = static_cast<float>(gbufDbgMode);
            dbgU.vibrance = (dbgColorTex != nil) ? 1.0f : 0.0f;
            dbgU.isDepthReversed = (frame.isDepthReversed && !(didUniversalReplay && planBDepthSynced)) ? 1.0f : 0.0f;
            if (didUniversalReplay) {
                // Mode 5 reuses two inactive PP lanes for the live GL depth coefficients.
                dbgU.fogIntensity = eu.gbufferProjection[10];
                dbgU.vignetteSharpen = eu.gbufferProjection[14];
            }
            dbgU.nearPlane = eu.nearPlane;
            dbgU.farPlane = eu.farPlane;
            id<MTLTexture> dbgTarget = useMetalFX ? res.postOut : realDrawableColor;
            encodeFullscreenPass(cmdBuf, dbgTarget, res.gbufDebugViewPSO,
                                 dbgColorTex ?: res.shadowWhiteTex, dbgDepthTex, nil,
                                 res.linearSampler, res.nearestSampler, dbgU, @"MRTX_GBufDebugView");
            if (probeBuf && probeMeta && (dbgTarget.usage & MTLTextureUsageShaderRead) != 0) {
                encodeProbeCheckpoint(cmdBuf, res.probePSO, probeBuf, probeMeta,
                                      dbgTarget, dbgDepthTex ?: probeDepthTex,
                                      @"gbuf_debug", [NSString stringWithFormat:@"mode=%d", gbufDbgMode]);
            }
            if (useMetalFX) {
#if MRTX_HAS_METALFX_HEADERS
                if (@available(iOS 16.0, *)) {
                    id<MTLFXSpatialScaler> scaler = res.spatialScaler;
                    if (scaler && res.quadCopyPSO) {
                        if (!res.upscaleOut || res.upscaleOut.width != realDrawableColor.width ||
                            res.upscaleOut.height != realDrawableColor.height ||
                            res.upscaleOut.pixelFormat != realDrawableColor.pixelFormat) {
                            MTLTextureUsage upUsage = scaler.outputTextureUsage |
                                                      MTLTextureUsageShaderWrite |
                                                      MTLTextureUsageShaderRead |
                                                      MTLTextureUsageRenderTarget;
                            res.upscaleOut = makePrivateTexture(res.device,
                                                                realDrawableColor.width,
                                                                realDrawableColor.height,
                                                                realDrawableColor.pixelFormat,
                                                                upUsage,
                                                                @"MRTX_UpscaleOut");
                        }
                        if (res.upscaleOut) {
                            scaler.colorTexture = res.postOut;
                            scaler.outputTexture = res.upscaleOut;
                            scaler.inputContentWidth = res.renderW;
                            scaler.inputContentHeight = res.renderH;
                            [scaler encodeToCommandBuffer:cmdBuf];
                            metalrtx::PostProcessUniforms rawCopyU{};
                            encodeFullscreenPass(cmdBuf, realDrawableColor, res.quadCopyPSO,
                                                 res.upscaleOut, nil, nil,
                                                 res.linearSampler, nil, rawCopyU, @"MRTX_UpscaleCopy");
                        }
                    }
                }
#endif
            }
            if (probeBuf && probeMeta.count > 0) {
                attachProbeReadbackHandler(cmdBuf, probeBuf, depthProbeBuf, probeMeta,
                                           probeHeader, probePackLabel, probeProfileLabel,
                                           1.0f, false, true);
            }
            return YES;
        }
    }

    if (!encodeStage(didUniversalReplay ? planb::Stage::Composite : planb::Stage::All)) return NO;
    if (didUniversalReplay && lightingFrame.hasLiveCamPos &&
        std::strcmp(lightingFrame.projSrc, "planB") == 0) {
        std::lock_guard<std::mutex> lock(renderMutex());
        envTracker().planBHistory.publish(pack.compileToken, eu.frameCounter,
            (unsigned)res.worldColor.width, (unsigned)res.worldColor.height, frame.settings.dimensionOverride,
            eu.gbufferProjection, eu.gbufferModelView, eu.cameraPosition, eu.upPosition[3]);
    }

    if (!isNativePack && pack.persistentColortexMask != 0) {
        uint16_t mask = pack.persistentPingFlipMask;
        for (int pi = 0; pi < 16; ++pi) {
            if ((pack.persistentColortexMask & (1u << (uint32_t)pi)) != 0) {
                if (pingFlip[pi]) mask = static_cast<uint16_t>(mask | (1u << (uint32_t)pi));
                else mask = static_cast<uint16_t>(mask & ~(1u << (uint32_t)pi));
            }
        }
        pack.persistentPingFlipMask = mask;
    }

    if (!finalSourceTex) {
        finalSourceTex = pack.passes.lastObject.renderTargetTex ?: activeColortex[0] ?: res.worldColor;
    }

    // Apply global Pack Exposure & optional Reinhard soft tonemap ONLY on final presentation
    // of converted .mclpack packs (never double-tonemap native_metal packs or raw copies).
    metalrtx::PostProcessUniforms presentU{};
    if (!isNativePack && !fusedPresentation) {
        presentU.fogIntensity = 1.0f;
        presentU.exposure = frame.settings.packExposureGain;
        presentU.vignetteSharpen = frame.settings.packSoftTonemap ? (didUniversalReplay ? 2.f : 1.f) : 0.f;
    }

    // Native hand and HUD begin after this function and keep their own
    // cleared depth. Only the verified world overlay belongs here.
    const bool hasOverlays = didUniversalReplay && !overlays.empty() && !frame.isDepthReversed &&
        res.worldDepth.pixelFormat == MTLPixelFormatDepth32Float_Stencil8 && res.planBDepthReadOnlyState;
    auto drawOverlays = [&](id<MTLTexture> target) -> bool {
        if (!hasOverlays) return true;
        if (!target || target.width != res.worldDepth.width || target.height != res.worldDepth.height ||
            target.pixelFormat != res.worldColorFormat) return false;
        MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
        rpd.colorAttachments[0].texture = target;
        rpd.colorAttachments[0].loadAction = MTLLoadActionLoad;
        rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
        rpd.depthAttachment.texture = res.worldDepth;
        rpd.depthAttachment.loadAction = MTLLoadActionLoad;
        rpd.depthAttachment.storeAction = MTLStoreActionStore;
        rpd.stencilAttachment.texture = res.worldDepth;
        rpd.stencilAttachment.loadAction = MTLLoadActionLoad;
        rpd.stencilAttachment.storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> enc =
            reinterpret_cast<id<MTLRenderCommandEncoder> (*)(id, SEL, MTLRenderPassDescriptor *)>(origEncImp)(cmdBuf, encSel, rpd);
        if (!enc) return false;
        enc.label = @"MRTX_WorldOverlays";
        [enc setDepthStencilState:res.planBDepthReadOnlyState];
        for (const auto &d : overlays) {
            [enc setRenderPipelineState:d.overlayPSO];
            [enc setFrontFacingWinding:d.frontFacingWinding];
            [enc setCullMode:d.cullMode];
            [enc setVertexBuffer:d.vb0 offset:d.vb0Offset atIndex:0];
            [enc setVertexBuffer:d.vb1 offset:d.vb1Offset atIndex:1];
            [enc setFragmentBuffer:d.overlayFragment offset:d.overlayOffset atIndex:0];
            [enc setFragmentTexture:d.tex0 atIndex:0];
            if (d.tex1) [enc setFragmentTexture:d.tex1 atIndex:1];
            if (d.tex2) [enc setFragmentTexture:d.tex2 atIndex:2];
            for (unsigned i=0;i<3;++i)
                [enc setFragmentSamplerState:(d.samplers[i] ?: res.nearestSampler) atIndex:i];
            [enc drawIndexedPrimitives:d.primitiveType indexCount:d.indexCount indexType:d.indexType
                           indexBuffer:d.indexBuffer indexBufferOffset:d.indexBufferOffset
                         instanceCount:d.instanceCount baseVertex:d.baseVertex baseInstance:d.baseInstance];
        }
        [enc endEncoding];
        recordPassGraphDescriptor(rpd, enc.label, nil, true, static_cast<uint32_t>(overlays.size()));
        return true;
    };

    if (useMetalFX && finalSourceTex) {
#if MRTX_HAS_METALFX_HEADERS
        if (@available(iOS 16.0, *)) {
            id<MTLFXSpatialScaler> scaler = res.spatialScaler;
            if (scaler && res.quadCopyPSO) {
                BOOL appliedToPostOut = NO;
                if (finalSourceTex != res.postOut) {
                    encodeFullscreenPass(cmdBuf, res.postOut, res.quadCopyPSO,
                                         finalSourceTex, nil, nil,
                                         res.linearSampler, nil, presentU, @"MRTX_PackToPostOut");
                    appliedToPostOut = YES;
                }
                if (!drawOverlays(res.postOut)) return NO;
                const bool direct = didUniversalReplay && (appliedToPostOut || fusedPresentation) &&
                    !realDrawableColor.framebufferOnly &&
                    (realDrawableColor.usage & scaler.outputTextureUsage) == scaler.outputTextureUsage &&
                    realDrawableColor.pixelFormat == res.postOut.pixelFormat &&
                    realDrawableColor.width == scaler.outputWidth && realDrawableColor.height == scaler.outputHeight;
                if (!direct && (!res.upscaleOut || res.upscaleOut.width != realDrawableColor.width ||
                    res.upscaleOut.height != realDrawableColor.height ||
                    res.upscaleOut.pixelFormat != realDrawableColor.pixelFormat)) {
                    MTLTextureUsage upUsage = scaler.outputTextureUsage |
                                              MTLTextureUsageShaderWrite |
                                              MTLTextureUsageShaderRead |
                                              MTLTextureUsageRenderTarget;
                    res.upscaleOut = makePrivateTexture(res.device,
                                                        realDrawableColor.width,
                                                        realDrawableColor.height,
                                                        realDrawableColor.pixelFormat,
                                                        upUsage,
                                                        @"MRTX_UpscaleOut");
                }
                if (direct || res.upscaleOut) {
                    scaler.colorTexture = res.postOut;
                    scaler.outputTexture = direct ? realDrawableColor : res.upscaleOut;
                    scaler.inputContentWidth = res.renderW;
                    scaler.inputContentHeight = res.renderH;
                    [scaler encodeToCommandBuffer:cmdBuf];

                    metalrtx::PostProcessUniforms rawCopyU{};
                    if (!direct) encodeFullscreenPass(cmdBuf, realDrawableColor, res.quadCopyPSO,
                                         res.upscaleOut, nil, nil,
                                         res.linearSampler, nil,
                                         appliedToPostOut ? rawCopyU : presentU,
                                         @"MRTX_UpscaleCopy");
                } else {
                    metalrtx::PostProcessUniforms raw{};
                    if (!encodeFullscreenPass(cmdBuf, realDrawableColor, res.quadCopyPSO, res.postOut,
                                              nil, nil, res.linearSampler, nil, appliedToPostOut ? raw : presentU,
                                              @"MRTX_ScaleFallback")) return NO;
                }
            }
        }
#endif
    } else if (finalSourceTex && res.quadCopyPSO) {
        id<MTLTexture> target = hasOverlays && frame.isScaledDown ? res.worldColor : realDrawableColor;
        if ((target != finalSourceTex &&
             !encodeFullscreenPass(cmdBuf, target, res.quadCopyPSO, finalSourceTex, nil, nil,
                                   res.linearSampler, nil, presentU, @"MRTX_PackFinalPresent")) ||
            !drawOverlays(target)) return NO;
        if (target != realDrawableColor) {
            metalrtx::PostProcessUniforms raw{};
            if (!encodeFullscreenPass(cmdBuf, realDrawableColor, res.quadCopyPSO, target, nil, nil,
                                      res.linearSampler, nil, raw, @"MRTX_OverlayUpscale")) return NO;
        }
    }

    // Schedule readback of deep probe results asynchronously once the GPU finishes this frame.
    if (probeBuf && probeMeta.count > 0) {
        if ((realDrawableColor.usage & MTLTextureUsageShaderRead) != 0) {
            encodeProbeCheckpoint(cmdBuf, res.probePSO, probeBuf, probeMeta,
                                  realDrawableColor, probeDepthTex, @"presented", @"drawable");
        } else if (probeHeader) {
            [probeHeader appendFormat:@"  [NOTE] drawable is RenderTarget-only (%lux%lu); [POST_COPY] computed from finalSourceTex.\n",
                                      (unsigned long)realDrawableColor.width, (unsigned long)realDrawableColor.height];
        }
        const float gainSnapshot = isNativePack ? 1.0f : frame.settings.packExposureGain;
        const bool tmSnapshot = (!isNativePack && frame.settings.packSoftTonemap);
        const bool isNativeSnap = isNativePack || fusedPresentation;
        attachProbeReadbackHandler(cmdBuf, probeBuf, depthProbeBuf, probeMeta,
                                   probeHeader, probePackLabel, probeProfileLabel,
                                   gainSnapshot, tmSnapshot, isNativeSnap);
    }

    return YES;
}

void executePostProcessOnCommandBuffer(id<MTLCommandBuffer> cmdBuf,
                                       id<MTLTexture> realDrawableColor,
                                       const ActiveWorldFrame &frame) {
    if (planBModeActive()) {
        planBClearRecordedDraws();
        return;
    }
    MRTXRenderResources *res = g_res;
    if (!cmdBuf || !realDrawableColor || !res || !res.pipelinesReady || res.compileFailed) {
        planBClearRecordedDraws();
        return;
    }

    const MetalRTXSettingsSnapshot &s = frame.settings;
    MRTXCompiledPack *activePack = [[MRTXPackManager shared] currentCompiledPack];
    const BOOL useMetalFX = (frame.isScaledDown && s.useMetalFXSpatial && res.spatialScaler != nil && res.postOut != nil);

    if (frame.isScaledDown) {
        logScaleConfigOnce(realDrawableColor.width, realDrawableColor.height,
                           res.worldColor.width, res.worldColor.height,
                           realDrawableColor.pixelFormat,
                           s.useMetalFXSpatial, useMetalFX);
    }

    // Run active .mclpack pass graph if compiled and ready.
    if (activePack && activePack.ready) {
        if (!frame.vvActive && !frame.opaqueDepthCaptured && !activePack.gbuffersTerrainPass) {
            encodeOpaqueDepthSnapshot(cmdBuf);
        }
        @try {
            if (executePackOnCommandBuffer(cmdBuf, realDrawableColor, frame, activePack)) {
                return;
            }
        } @catch (NSException *ex) {
            writeErrorLogAsync([NSString stringWithFormat:@"Active pack execution exception (falling back to built-in): %@", ex]);
        }
    }
    planBClearRecordedDraws();

    // Built-in default pipeline.
    if (frame.vvActive && res.vvGbufC1 && res.quadCopyPSO && res.worldColor &&
        (res.vvGbufC1.usage & MTLTextureUsageShaderRead) != 0) {
        metalrtx::PostProcessUniforms seedU{};
        encodeFullscreenPass(cmdBuf, res.worldColor, res.quadCopyPSO,
                             res.vvGbufC1, nil, nil,
                             res.linearSampler, nil, seedU, @"MRTX_VVSeedWorldColor");
    }
    id<MTLTexture> builtinDepthTex =
        (frame.vvActive && res.vvPostWaterDepthRaw && (res.vvPostWaterDepthRaw.usage & MTLTextureUsageShaderRead) != 0)
        ? res.vvPostWaterDepthRaw
        : ((frame.vvActive && res.vvOpaqueDepthRaw && (res.vvOpaqueDepthRaw.usage & MTLTextureUsageShaderRead) != 0)
            ? res.vvOpaqueDepthRaw
            : res.worldDepth);
    id<MTLTexture> compositeTarget = useMetalFX ? res.postOut : realDrawableColor;

    metalrtx::PostProcessUniforms u{};
    u.bloomIntensity = s.bloomIntensity;
    u.fogIntensity = s.fogIntensity;
    u.exposure = s.exposure;
    u.vibrance = s.vibrance;
    u.isDepthReversed = frame.isDepthReversed ? 1.0f : 0.0f;
    u.encodeSRGB = isSRGBPixelFormat(compositeTarget.pixelFormat) ? 0.0f : 1.0f;
    u.vignetteSharpen = s.vignetteSharpen ? 1.0f : 0.0f;
    u.nearPlane = 0.025f;
    u.farPlane = 512.0f;
    u.timeSec = static_cast<float>(std::fmod(CACurrentMediaTime(), 3600.0));

    // Bloom Dual-Kawase pyramid (skip entirely when bloom == 0 for extra FPS).
    if (s.bloomIntensity > 0.001f) {
        u.texelSizeX = 1.0f / static_cast<float>(std::max<NSUInteger>(res.worldColor.width, 1));
        u.texelSizeY = 1.0f / static_cast<float>(std::max<NSUInteger>(res.worldColor.height, 1));
        encodeFullscreenPass(cmdBuf, res.bloomA, res.bloomExtractPSO,
                             res.worldColor, builtinDepthTex, nil, res.linearSampler, res.nearestSampler, u, @"MRTX_BloomExtract");

        u.texelSizeX = 1.0f / static_cast<float>(std::max<NSUInteger>(res.bloomA.width, 1));
        u.texelSizeY = 1.0f / static_cast<float>(std::max<NSUInteger>(res.bloomA.height, 1));
        encodeFullscreenPass(cmdBuf, res.bloomB, res.kawaseDownPSO,
                             res.bloomA, nil, nil, res.linearSampler, nil, u, @"MRTX_KawaseDown1");

        u.texelSizeX = 1.0f / static_cast<float>(std::max<NSUInteger>(res.bloomB.width, 1));
        u.texelSizeY = 1.0f / static_cast<float>(std::max<NSUInteger>(res.bloomB.height, 1));
        encodeFullscreenPass(cmdBuf, res.bloomC, res.kawaseDownPSO,
                             res.bloomB, nil, nil, res.linearSampler, nil, u, @"MRTX_KawaseDown2");

        u.texelSizeX = 1.0f / static_cast<float>(std::max<NSUInteger>(res.bloomC.width, 1));
        u.texelSizeY = 1.0f / static_cast<float>(std::max<NSUInteger>(res.bloomC.height, 1));
        encodeFullscreenPass(cmdBuf, res.bloomB, res.kawaseUpPSO,
                             res.bloomC, nil, nil, res.linearSampler, nil, u, @"MRTX_KawaseUp1");

        u.texelSizeX = 1.0f / static_cast<float>(std::max<NSUInteger>(res.bloomB.width, 1));
        u.texelSizeY = 1.0f / static_cast<float>(std::max<NSUInteger>(res.bloomB.height, 1));
        encodeFullscreenPass(cmdBuf, res.bloomA, res.kawaseUpPSO,
                             res.bloomB, nil, nil, res.linearSampler, nil, u, @"MRTX_KawaseUp2");
    }

    // Main composite (Fog + Bloom + ACES + Exposure + Vibrance + Sharpen/Vignette).
    u.texelSizeX = 1.0f / static_cast<float>(std::max<NSUInteger>(res.worldColor.width, 1));
    u.texelSizeY = 1.0f / static_cast<float>(std::max<NSUInteger>(res.worldColor.height, 1));
    encodeFullscreenPass(cmdBuf, compositeTarget, res.compositePSO,
                         res.worldColor, builtinDepthTex, res.bloomA, res.linearSampler, res.nearestSampler, u, @"MRTX_Composite");

    // Optional MetalFX Spatial Upscaling to native full drawable resolution.
    // ALWAYS copies upscaleOut -> realDrawableColor via a fullscreen render pass
    // (NEVER raw MTLBlitCommandEncoder copyFromTexture, which rotated/corrupted
    // CAMetalDrawable on iPadOS 27.4 Beta).
#if MRTX_HAS_METALFX_HEADERS
    if (useMetalFX) {
        if (@available(iOS 16.0, *)) {
            id<MTLFXSpatialScaler> scaler = res.spatialScaler;
            if (scaler && res.quadCopyPSO) {
                if (!res.upscaleOut || res.upscaleOut.width != realDrawableColor.width ||
                    res.upscaleOut.height != realDrawableColor.height ||
                    res.upscaleOut.pixelFormat != realDrawableColor.pixelFormat) {
                    MTLTextureUsage upUsage = scaler.outputTextureUsage |
                                              MTLTextureUsageShaderWrite |
                                              MTLTextureUsageShaderRead |
                                              MTLTextureUsageRenderTarget;
                    res.upscaleOut = makePrivateTexture(res.device,
                                                        realDrawableColor.width,
                                                        realDrawableColor.height,
                                                        realDrawableColor.pixelFormat,
                                                        upUsage,
                                                        @"MRTX_UpscaleOut");
                }
                if (res.upscaleOut) {
                    scaler.colorTexture = res.postOut;
                    scaler.outputTexture = res.upscaleOut;
                    scaler.inputContentWidth = res.renderW;
                    scaler.inputContentHeight = res.renderH;
                    [scaler encodeToCommandBuffer:cmdBuf];

                    // Upright fullscreen triangle copy pass -> realDrawableColor.
                    metalrtx::PostProcessUniforms copyU{};
                    encodeFullscreenPass(cmdBuf, realDrawableColor, res.quadCopyPSO,
                                         res.upscaleOut, nil, nil,
                                         res.linearSampler, nil, copyU, @"MRTX_UpscaleCopy");
                }
            }
        }
    }
#endif
}

// ---------------------------------------------------------------------------
// On-Demand 1-Frame Logger Serialization (kept from Phase 0)
// ---------------------------------------------------------------------------

NSDictionary *serializeAttachment(const AttachmentSnapshot &a, bool includeIndex) {
    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithCapacity:10];
    if (includeIndex) d[@"index"] = @(a.index);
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
    if (!g_ioQueue) return;
    auto *heapDump = new FrameDump(std::move(dumpToWrite));
    dispatch_async(g_ioQueue, ^{
        std::unique_ptr<FrameDump> dumpPtr(heapDump);
        const FrameDump &dump = *dumpPtr;
        @autoreleasepool {
            NSMutableArray *passesArr = [NSMutableArray arrayWithCapacity:dump.passes.size()];
            for (const auto &p : dump.passes) {
                NSMutableArray *colorsArr = [NSMutableArray arrayWithCapacity:p.colorAttachments.size()];
                for (const auto &c : p.colorAttachments) [colorsArr addObject:serializeAttachment(c, true)];

                NSMutableArray *drawsArr = [NSMutableArray arrayWithCapacity:p.draws.size()];
                for (const auto &dr : p.draws) {
                    NSMutableArray *vbArr = [NSMutableArray arrayWithCapacity:dr.vertexBuffers.size()];
                    for (const auto &b : dr.vertexBuffers) {
                        [vbArr addObject:@{@"index": @(b.index), @"length": @(b.length), @"offset": @(b.offset), @"isBytes": @(b.isBytes)}];
                    }
                    NSMutableArray *fbArr = [NSMutableArray arrayWithCapacity:dr.fragmentBuffers.size()];
                    for (const auto &b : dr.fragmentBuffers) {
                        [fbArr addObject:@{@"index": @(b.index), @"length": @(b.length), @"offset": @(b.offset), @"isBytes": @(b.isBytes)}];
                    }
                    NSMutableArray *ftArr = [NSMutableArray arrayWithCapacity:dr.fragmentTextures.size()];
                    for (const auto &t : dr.fragmentTextures) {
                        [ftArr addObject:@{
                            @"index": @(t.index), @"width": @(t.width), @"height": @(t.height),
                            @"depth": @(t.depth), @"mipmapLevelCount": @(t.mipmapLevelCount),
                            @"textureType": textureTypeName(t.textureType),
                            @"pixelFormat": pixelFormatName(t.pixelFormat),
                            @"storageMode": storageModeName(t.storageMode),
                            @"usage": @(t.usage), @"usageFlags": textureUsageFlags(t.usage),
                            @"label": toNSString(t.label)
                        }];
                    }
                    NSMutableDictionary *draw = [@{
                        @"drawIndex": @(dr.drawIndex), @"isIndexed": @(dr.isIndexed),
                        @"primitiveType": primitiveTypeName(dr.primitiveType),
                        @"count": @(dr.count),
                        @"indexType": dr.isIndexed ? indexTypeName(dr.indexType) : [NSNull null],
                        @"instanceCount": @(dr.instanceCount),
                        @"vertexStartOrBaseVertex": @(dr.vertexStartOrBaseVertex),
                        @"baseInstance": @(dr.baseInstance),
                        @"pipeline": @{@"label": toNSString(dr.pipelineLabel),
                                       @"hash": [NSString stringWithFormat:@"0x%016llx", static_cast<unsigned long long>(dr.pipelineHash)]},
                        @"vertexBuffers": vbArr, @"fragmentBuffers": fbArr, @"fragmentTextures": ftArr
                    } mutableCopy];
                    if (dr.worldSignature) draw[@"worldSignature"] = dr.worldSignature;
                    [drawsArr addObject:draw];
                }

                [passesArr addObject:@{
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
                }];
            }

            NSISO8601DateFormatter *iso = [[NSISO8601DateFormatter alloc] init];
            NSString *isoStr = [iso stringFromDate:[NSDate dateWithTimeIntervalSince1970:dump.timestampEpoch]] ?: @"";
            NSBundle *bundle = [NSBundle mainBundle];
            NSMutableArray *samplesArr = [NSMutableArray arrayWithCapacity:dump.uniformSamples.size()];
            for (const auto &us : dump.uniformSamples) {
                NSMutableArray *flArr = [NSMutableArray arrayWithCapacity:us.floats.size()];
                for (float f : us.floats) {
                    if (std::isfinite(f)) [flArr addObject:@(f)];
                    else [flArr addObject:[NSNull null]];
                }
                [samplesArr addObject:@{
                    @"passIndex": @(us.passIndex),
                    @"drawIndex": @(us.drawIndex),
                    @"stage": toNSString(us.stage),
                    @"index": @(us.index),
                    @"length": @(us.length),
                    @"offset": @(us.offset),
                    @"storageMode": storageModeName(us.storageMode),
                    @"isBytes": @(us.isBytes),
                    @"nonFiniteCount": @(us.nonFiniteCount),
                    @"floats": flArr
                }];
            }

            NSDictionary *root = @{
                @"schemaVersion": @2,
                @"deviceName": toNSString(dump.device.name),
                @"gpuFamilies": @{
                    @"Apple7": @(dump.device.apple7), @"Apple8": @(dump.device.apple8),
                    @"Apple9": @(dump.device.apple9), @"Common3": @(dump.device.common3),
                    @"Mac2": @(dump.device.mac2),
                    @"MetalFX": @(dump.device.metalFXSpatial || dump.device.metalFXTemporal),
                    @"metalFXSpatial": @(dump.device.metalFXSpatial),
                    @"metalFXTemporal": @(dump.device.metalFXTemporal)
                },
                @"drawableSize": @{@"width": @(dump.drawableWidth), @"height": @(dump.drawableHeight)},
                @"totalRenderPasses": @(dump.passes.size()),
                @"totalDrawCalls": @(dump.totalDrawCalls),
                @"timestamp": isoStr, @"timestampEpoch": @(dump.timestampEpoch),
                @"appBundleId": [bundle bundleIdentifier] ?: @"unknown",
                @"appVersion": [bundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"unknown",
                @"appBuild": [bundle objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"unknown",
                @"triggerReason": toNSString(dump.triggerReason),
                @"frameCaptureComplete": @(dump.complete),
                @"maxRecordedDrawsPerPass": @(kMaxRecordedDrawsPerPass),
                @"renderChunkUniformSamples": samplesArr,
                @"renderPasses": passesArr
            };

            NSError *jsonErr = nil;
            NSData *data = [NSJSONSerialization dataWithJSONObject:root options:NSJSONWritingPrettyPrinted error:&jsonErr];
            if (!data || jsonErr) {
                MetalRTXMenuSetDumpStatus(@"Error");
                return;
            }
            NSArray<NSString *> *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
            if (!docs.firstObject) { MetalRTXMenuSetDumpStatus(@"Error"); return; }
            NSString *outPath = [docs.firstObject stringByAppendingPathComponent:@"metal_frame_dump.json"];
            BOOL ok = [data writeToFile:outPath options:NSDataWritingAtomic error:nil];
            MetalRTXMenuSetDumpStatus(ok ? @"Saved!" : @"Error");
            if (ok) {
                NSLog(@"[MetalRTX] Saved %@ (%lu passes, %llu draws)", outPath,
                      (unsigned long)dump.passes.size(), (unsigned long long)dump.totalDrawCalls);
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                MetalRTXMenuSetDumpStatus(@"Dump Frame");
            });
        }
    });
}

// Depth compare/write are properties of the creation descriptor. Store them
// on the state at creation (off the draw path) without retaining Metal objects.
static char dumpDepthKey;
static id<MTLDepthStencilState> mrx_newDepthState(id device, SEL cmd, MTLDepthStencilDescriptor *desc)
    __attribute__((ns_returns_retained)) {
    typedef id<MTLDepthStencilState> (*Create)(id, SEL, MTLDepthStencilDescriptor *) __attribute__((ns_returns_retained));
    auto create = reinterpret_cast<Create>(getOrigImp(device, cmd));
    id<MTLDepthStencilState> state = create ? create(device, cmd, desc) : nil;
    if (state && desc) {
        NSDictionary *values = @{@"compare": @(desc.depthCompareFunction), @"write": @(desc.depthWriteEnabled)};
        objc_setAssociatedObject(state, &dumpDepthKey, values, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return state;
}

// Snapshot while the draw's buffer offset is current. Never retain a pointer
// to setVertexBytes storage or read private Metal memory.
static NSDictionary *dumpDrawSignature(const ActiveEncoderState &enc, NSUInteger textureCount, uint32_t drawIndex) {
    if (!enc.worldPass) return nil;
    const auto &lm = enc.fragmentTextures[0], &atlas = enc.fragmentTextures[1];
    const bool sectionProbe = enc.renderChunk && drawIndex == 0;
    if (!sectionProbe && enc.renderChunk &&
        lm.bound && lm.width == 16 && lm.height == 16 && atlas.bound &&
        isStandardTerrainAtlasSize(atlas.width, atlas.height)) return nil;
    NSMutableDictionary *sig = [NSMutableDictionary dictionary];
    sig[@"worldPass"] = @(enc.worldPass);
    sig[@"pipelineState"] = enc.layout ?: @{@"unavailable": @"pipeline descriptor not observed"};
    sig[@"depthState"] = enc.depthState ?: @{@"compare": @(MTLCompareFunctionAlways), @"write": @NO};
    sig[@"fragmentTextureCount"] = @(textureCount);
    const auto &vb = enc.vertexBuffers[0];
    NSData *bytes = nil;
    if (vb.bound && vb.isBytes) {
        bytes = enc.inlineVB0;
    } else if (vb.bound && enc.vb0 && enc.vb0.storageMode == MTLStorageModeShared &&
               vb.offset < enc.vb0.length && enc.vb0.contents) {
        const NSUInteger count = std::min<NSUInteger>(256, enc.vb0.length - vb.offset);
        const auto *ptr = static_cast<const uint8_t *>(enc.vb0.contents) + vb.offset;
        bytes = [NSData dataWithBytes:ptr length:count];
        if (sectionProbe && enc.vb0.length - vb.offset >= 992) {
            NSData *block = [NSData dataWithBytes:ptr length:992];
            sig[@"sectionGlobalsBase64"] = [block base64EncodedStringWithOptions:0];
        }
    }
    if (bytes.length) {
        sig[@"vb0First256Base64"] = [bytes base64EncodedStringWithOptions:0];
        sig[@"vb0ByteCount"] = @(bytes.length);
    } else {
        sig[@"vb0Unavailable"] = vb.bound ? @"private, empty or invalid range" : @"unbound";
    }
    // Capture actor attributes only on a matching stream.
    if (enc.actor) {
        auto sample = [&](id<MTLBuffer> b, const BufferBinding &binding, NSUInteger count, NSString *key) {
            if (!binding.bound || !b || b.storageMode != MTLStorageModeShared || !b.contents ||
                binding.offset > b.length || b.length - binding.offset < count) return;
            NSData *data = [NSData dataWithBytes:static_cast<const uint8_t *>(b.contents) + binding.offset length:count];
            sig[key] = [data base64EncodedStringWithOptions:0];
        };
        sample(enc.actorVB1, enc.vertexBuffers[1], 3 * sizeof(PlanBActorVertex), @"actorVerticesBase64");
        sample(enc.actorFB0, enc.fragmentBuffers[0], 256, @"actorFragmentPrefixBase64");
    }
    return sig;
}

void finalizeCaptureLocked(bool complete) {
    if (captureState().load(std::memory_order_relaxed) != static_cast<int>(CaptureState::Capturing)) return;
    isCapturingFrame().store(false, std::memory_order_release);
    captureState().store(static_cast<int>(CaptureState::Idle), std::memory_order_release);
    g_finalizeOnNextEmptyEncoders = false;
    activeEncoders().clear();

    FrameDump &cur = currentFrame();
    cur.complete = complete;
    if (cur.device.name.empty() && deviceMeta().initialized) cur.device = deviceMeta();
    if (cur.drawableWidth <= 0.0 || cur.drawableHeight <= 0.0) {
        cur.drawableWidth = drawableWidth().load(std::memory_order_relaxed);
        cur.drawableHeight = drawableHeight().load(std::memory_order_relaxed);
    }
    FrameDump finished = std::move(cur);
    cur = FrameDump{};
    writeFrameDumpAsync(std::move(finished));
}

void startCaptureLocked(const char *reason) {
    FrameDump &cur = currentFrame();
    cur = FrameDump{};
    cur.triggerReason = reason ? reason : "manual";
    cur.timestampEpoch = [[NSDate date] timeIntervalSince1970];
    cur.drawableWidth = drawableWidth().load(std::memory_order_relaxed);
    cur.drawableHeight = drawableHeight().load(std::memory_order_relaxed);
    cur.device = deviceMeta();
    activeEncoders().clear();
    g_finalizeOnNextEmptyEncoders = false;
    captureState().store(static_cast<int>(CaptureState::Capturing), std::memory_order_release);
    isCapturingFrame().store(true, std::memory_order_release);
    MetalRTXMenuSetDumpStatus(@"Capturing...");
}

void recordDrawLocked(id encoder, bool isIndexed, NSUInteger primitiveType, uint64_t count,
                      NSUInteger indexType, uint64_t instanceCount, int64_t vertexStartOrBaseVertex, uint64_t baseInstance) {
    auto it = activeEncoders().find(reinterpret_cast<uintptr_t>((__bridge void *)encoder));
    if (it == activeEncoders().end()) return;
    ActiveEncoderState &enc = it->second;
    FrameDump &cur = currentFrame();
    if (enc.passVectorIndex >= cur.passes.size()) return;
    PassSnapshot &pass = cur.passes[enc.passVectorIndex];
    pass.totalDrawCalls++;
    cur.totalDrawCalls++;
    if (pass.draws.size() >= kMaxRecordedDrawsPerPass) return;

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
    dr.worldSignature = dumpDrawSignature(enc, dr.fragmentTextures.size(), dr.drawIndex);
    pass.draws.push_back(std::move(dr));
}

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

// ---------------------------------------------------------------------------
// Forward Declarations
// ---------------------------------------------------------------------------

void registerDeviceClass(id<MTLDevice> device);
void mrx_registerPlanBDeviceIfNeeded(id<MTLDevice> device);
void registerCommandQueueClass(id<MTLCommandQueue> queue);
void registerCommandBufferClass(id<MTLCommandBuffer> cmdBuf);
void registerRenderEncoderClass(id<MTLRenderCommandEncoder> encoder);

// ---------------------------------------------------------------------------
// Helper: Viewport / Scissor Scaling for Redirected Encoders
// ---------------------------------------------------------------------------

bool lookupScaledEncoder(id encoder, RedirectedEncoderInfo &out) {
    if (!hasScaledEncoders().load(std::memory_order_acquire)) return false;
    std::lock_guard<std::mutex> lock(renderMutex());
    auto &map = redirectedEncoders();
    auto it = map.find(reinterpret_cast<uintptr_t>((__bridge void *)encoder));
    if (it == map.end()) return false;
    out = it->second;
    return true;
}

MTLViewport scaleViewport(MTLViewport vp, const RedirectedEncoderInfo &info) {
    MTLViewport r = vp;
    r.originX = vp.originX * info.scaleX;
    r.originY = vp.originY * info.scaleY;
    r.width   = std::max(0.0, vp.width * info.scaleX);
    r.height  = std::max(0.0, vp.height * info.scaleY);
    if (r.originX < 0.0) r.originX = 0.0;
    if (r.originY < 0.0) r.originY = 0.0;
    if (r.originX + r.width > static_cast<double>(info.renderW)) {
        r.width = std::max(0.0, static_cast<double>(info.renderW) - r.originX);
    }
    if (r.originY + r.height > static_cast<double>(info.renderH)) {
        r.height = std::max(0.0, static_cast<double>(info.renderH) - r.originY);
    }
    return r;
}

MTLScissorRect scaleScissor(MTLScissorRect sc, const RedirectedEncoderInfo &info) {
    NSUInteger x = static_cast<NSUInteger>(std::floor(static_cast<double>(sc.x) * info.scaleX));
    NSUInteger y = static_cast<NSUInteger>(std::floor(static_cast<double>(sc.y) * info.scaleY));
    NSUInteger w = static_cast<NSUInteger>(std::ceil(static_cast<double>(sc.width) * info.scaleX));
    NSUInteger h = static_cast<NSUInteger>(std::ceil(static_cast<double>(sc.height) * info.scaleY));
    if (x >= info.renderW) x = info.renderW > 0 ? info.renderW - 1 : 0;
    if (y >= info.renderH) y = info.renderH > 0 ? info.renderH - 1 : 0;
    if (w > info.renderW - x) w = info.renderW - x;
    if (h > info.renderH - y) h = info.renderH - y;
    MTLScissorRect out = {x, y, w, h};
    return out;
}

// ---------------------------------------------------------------------------
// Swizzled RenderCommandEncoder Implementations
// ---------------------------------------------------------------------------

void mrx_setViewport(id self, SEL _cmd, MTLViewport viewport) {
    RedirectedEncoderInfo info{};
    if (lookupScaledEncoder(self, info)) {
        viewport = scaleViewport(viewport, info);
    }
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, MTLViewport)>(orig)(self, _cmd, viewport);
}

void mrx_setViewports(id self, SEL _cmd, const MTLViewport *viewports, NSUInteger count) {
    RedirectedEncoderInfo info{};
    if (viewports && count > 0 && lookupScaledEncoder(self, info)) {
        MTLViewport stackBuf[16];
        std::vector<MTLViewport> heapBuf;
        MTLViewport *dst = stackBuf;
        if (count > 16) { heapBuf.resize(count); dst = heapBuf.data(); }
        for (NSUInteger i = 0; i < count; ++i) dst[i] = scaleViewport(viewports[i], info);
        IMP orig = getOrigImp(self, _cmd);
        if (orig) reinterpret_cast<void (*)(id, SEL, const MTLViewport *, NSUInteger)>(orig)(self, _cmd, dst, count);
        return;
    }
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, const MTLViewport *, NSUInteger)>(orig)(self, _cmd, viewports, count);
}

void mrx_setScissorRect(id self, SEL _cmd, MTLScissorRect rect) {
    RedirectedEncoderInfo info{};
    if (lookupScaledEncoder(self, info)) {
        rect = scaleScissor(rect, info);
    }
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, MTLScissorRect)>(orig)(self, _cmd, rect);
}

void mrx_setScissorRects(id self, SEL _cmd, const MTLScissorRect *rects, NSUInteger count) {
    RedirectedEncoderInfo info{};
    if (rects && count > 0 && lookupScaledEncoder(self, info)) {
        MTLScissorRect stackBuf[16];
        std::vector<MTLScissorRect> heapBuf;
        MTLScissorRect *dst = stackBuf;
        if (count > 16) { heapBuf.resize(count); dst = heapBuf.data(); }
        for (NSUInteger i = 0; i < count; ++i) dst[i] = scaleScissor(rects[i], info);
        IMP orig = getOrigImp(self, _cmd);
        if (orig) reinterpret_cast<void (*)(id, SEL, const MTLScissorRect *, NSUInteger)>(orig)(self, _cmd, dst, count);
        return;
    }
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, const MTLScissorRect *, NSUInteger)>(orig)(self, _cmd, rects, count);
}


// PLAN_B_PHASE1B_BEGIN
constexpr size_t kPlanBFragOffLightDir1040 = 0x060;
constexpr NSUInteger kPlanBMaxColorAttachments = 8;
constexpr NSUInteger kPlanBFragBytesSnap = 1280; // Also needed to restore inline bindings after debug draws.

struct PlanBPSODescCache {
    MTLVertexDescriptor *vertexDescriptor = nil;
    MTLPixelFormat colorFormats[kPlanBMaxColorAttachments] = {};
    MTLPixelFormat depthFormat = MTLPixelFormatInvalid;
    MTLPixelFormat stencilFormat = MTLPixelFormatInvalid;
    NSUInteger sampleCount = 1;
    BOOL blendingEnabled[kPlanBMaxColorAttachments] = {};
    MTLBlendOperation rgbBlendOp[kPlanBMaxColorAttachments] = {};
    MTLBlendOperation alphaBlendOp[kPlanBMaxColorAttachments] = {};
    MTLBlendFactor srcRGBBlend[kPlanBMaxColorAttachments] = {};
    MTLBlendFactor dstRGBBlend[kPlanBMaxColorAttachments] = {};
    MTLBlendFactor srcAlphaBlend[kPlanBMaxColorAttachments] = {};
    MTLBlendFactor dstAlphaBlend[kPlanBMaxColorAttachments] = {};
    MTLColorWriteMask writeMask[kPlanBMaxColorAttachments] = {};
    uint32_t vertexAttrCount = 0;
    bool isRenderChunk4Attr = false;
    bool actorStream = false;
    planb::Stream stream = planb::Stream::Unknown;
    uint64_t pipelineHash = 0;
    uint32_t colorAttachmentCount = 0;
    bool hasDepth = false;
};

struct PlanBEncoderState {
    bool world = false, depthWrite = false;
    uint32_t compare = 0, textureMask = 0;
    __weak id<MTLSamplerState> samplers[3] = {};
    __weak id<MTLRenderPipelineState> pso = nil;
    __weak id<MTLBuffer> vb0 = nil;
    NSUInteger vb0Offset = 0;
    uint64_t vb0Length = 0;
    __weak id<MTLBuffer> vb1 = nil;
    NSUInteger vb1Offset = 0;
    uint64_t vb1Length = 0;
    __weak id<MTLTexture> fragTex0 = nil;
    __weak id<MTLTexture> fragTex1 = nil;
    __weak id<MTLTexture> fragTex2 = nil;
    uint64_t fragTex0W = 0;
    uint64_t fragTex0H = 0;
    uint64_t fragTex1W = 0;
    uint64_t fragTex1H = 0;
    __weak id<MTLBuffer> fragBuf0 = nil;
    NSUInteger fragBuf0Offset = 0;
    uint64_t fragBuf0Length = 0;
    bool fragBuf0IsBytes = false;
    uint8_t fragBuf0Bytes[kPlanBFragBytesSnap] = {};
    MTLCullMode cullMode = MTLCullModeNone;
    MTLWinding frontFacingWinding = MTLWindingClockwise;
};

struct PlanBSkipCounters {
    std::atomic<uint32_t> encMiss{0};
    std::atomic<uint32_t> psoNil{0};
    std::atomic<uint32_t> descMiss{0};
    std::atomic<uint32_t> attrMismatch{0};
    std::atomic<uint32_t> lastAttrCount{0};
    std::atomic<uint32_t> lastVDNil{0};
    std::atomic<uint32_t> skipEmpty{0};
    std::atomic<uint32_t> skipVV{0};
    std::atomic<uint32_t> skipNoDepth{0};
    std::atomic<uint32_t> skipTex{0};
    std::atomic<uint32_t> skipBuf{0};
};

struct PlanBSkipSnapshot {
    uint32_t encMiss = 0;
    uint32_t psoNil = 0;
    uint32_t descMiss = 0;
    uint32_t attrMismatch = 0;
    uint32_t lastAttrCount = 0;
    bool lastVDNil = false;
    uint32_t skipEmpty = 0;
    uint32_t skipVV = 0;
    uint32_t skipNoDepth = 0;
    uint32_t skipTex = 0;
    uint32_t skipBuf = 0;
    uint32_t descCount = 0;
};

struct PlanBRuntimeState {
    std::recursive_mutex mutex;
    planb::ChunkPipelines chunks;
    id<MTLDevice> device = nil;
    id<MTLLibrary> library = nil;
    id<MTLFunction> vs = nil;
    id<MTLFunction> fs = nil;
    bool libraryFailed = false;
    id<MTLLibrary> gbufLibrary = nil;
    id<MTLFunction> gbufVS = nil;
    id<MTLFunction> gbufFS = nil;
    id<MTLRenderPipelineState> gbufPSO = nil;
    uint64_t gbufMRTKey = 0;
    MTLVertexDescriptor *gbufVD = nil;
    bool gbufLibraryFailed = false;
    bool gbufPSOFailed = false;
    std::unordered_map<uintptr_t, PlanBPSODescCache> descs;
    std::unordered_map<uintptr_t, id<MTLRenderPipelineState>> psoCache;
    std::unordered_set<uintptr_t> psoFailed;
    PlanBSkipCounters skip;
    PlanBSkipSnapshot lastSkip;
};

PlanBRuntimeState &planBState() { static auto *v = new PlanBRuntimeState(); return *v; }
std::unordered_map<uintptr_t, PlanBEncoderState> &planBEncoders() {
    static auto *v = new std::unordered_map<uintptr_t, PlanBEncoderState>();
    return *v;
}
std::atomic<int> &planBModeAtomic() { static auto *v = new std::atomic<int>(0); return *v; }

std::atomic<uint64_t> &planBHookedDraws() { static auto *v = new std::atomic<uint64_t>(0); return *v; }
std::atomic<uint64_t> &planBSkippedDraws() { static auto *v = new std::atomic<uint64_t>(0); return *v; }
std::atomic<uint32_t> &planBLastTelemetryFrame() { static auto *v = new std::atomic<uint32_t>(0xFFFFFFFFu); return *v; }
std::atomic<int> &planBLastTelemetryMode() { static auto *v = new std::atomic<int>(-999); return *v; }
std::atomic<uint32_t> &planBLastFrameHookedDraws() { static auto *v = new std::atomic<uint32_t>(0); return *v; }
std::atomic<uint32_t> &planBLiveFrameHookedDraws() { static auto *v = new std::atomic<uint32_t>(0); return *v; }
std::atomic<uint32_t> &planBTotalPsoCached() { static auto *v = new std::atomic<uint32_t>(0); return *v; }
std::atomic<int32_t> &planBPsoCompileStatus() { static auto *v = new std::atomic<int32_t>(0); return *v; }
std::atomic<bool> &planBDetectedVVAtomic() { static auto *v = new std::atomic<bool>(false); return *v; }
std::atomic<bool> &planBLastFrameDetectedVVAtomic() { static auto *v = new std::atomic<bool>(false); return *v; }
std::atomic<uint32_t> &planBPresentFrameCounter() { static auto *v = new std::atomic<uint32_t>(0); return *v; }
std::atomic<uint32_t> &planBLastSkipLogFrame() { static auto *v = new std::atomic<uint32_t>(0xFFFFFFFFu); return *v; }
std::atomic<int> &planBLastSkipLogMode() { static auto *v = new std::atomic<int>(-999); return *v; }
// Normalized default (0.30, 0.85, 0.43) updated once/present from live worldTime.
std::atomic<float> &planBFallbackSunX() { static auto *v = new std::atomic<float>(0.30039f); return *v; }
std::atomic<float> &planBFallbackSunY() { static auto *v = new std::atomic<float>(0.85110f); return *v; }
std::atomic<float> &planBFallbackSunZ() { static auto *v = new std::atomic<float>(0.43056f); return *v; }
std::mutex &planBCameraMutex() { static auto *v = new std::mutex(); return *v; }
PlanBLiveCameraFrame &planBLiveCameraState() { static auto *v = new PlanBLiveCameraFrame(); return *v; }
std::atomic<uint32_t> &planBCamLastCapturedFrame() { static auto *v = new std::atomic<uint32_t>(0xFFFFFFFFu); return *v; }
std::mutex &planBRecordedDrawsMutex() { static auto *v = new std::mutex(); return *v; }
std::vector<PlanBRecordedDraw> &planBRecordedDrawsVec() { static auto *v = new std::vector<PlanBRecordedDraw>(); return *v; }
std::atomic<uint32_t> &planBRecordedSkippedNoTex() { static auto *v = new std::atomic<uint32_t>(0); return *v; }
std::atomic<bool> &planBHasActivePack() { static auto *v = new std::atomic<bool>(false); return *v; }
std::atomic<bool> &planBInWorld() { static auto *v = new std::atomic<bool>(false); return *v; }
std::atomic<uint32_t> &planBLastGBufLogFrame() { static auto *v = new std::atomic<uint32_t>(0xFFFFFFFFu); return *v; }
std::atomic<int> &planBLastGBufLogEnabled() { static auto *v = new std::atomic<int>(-1); return *v; }

enum class PlanBIndexedDrawKind : uint8_t {
    kPlain,
    kInst,
    kInstBase,
};

thread_local bool g_planBInDrawHook = false;

struct PlanBDrawHookGuard {
    bool prev;
    PlanBDrawHookGuard() noexcept : prev(g_planBInDrawHook) { g_planBInDrawHook = true; }
    ~PlanBDrawHookGuard() noexcept { g_planBInDrawHook = prev; }
    PlanBDrawHookGuard(const PlanBDrawHookGuard &) = delete;
    PlanBDrawHookGuard &operator=(const PlanBDrawHookGuard &) = delete;
};

extern "C" void MetalRTXSetPlanBMode(int mode) {
    if (mode < 0 || mode > 3) mode = 0;
    const int prev = planBModeAtomic().exchange(mode, std::memory_order_relaxed);
    planBLastTelemetryFrame().store(0xFFFFFFFFu, std::memory_order_relaxed);
    planBLastTelemetryMode().store(-999, std::memory_order_relaxed);
    planBLiveFrameHookedDraws().store(0, std::memory_order_relaxed);
    planBDetectedVVAtomic().store(false, std::memory_order_relaxed);
    planBLastFrameDetectedVVAtomic().store(false, std::memory_order_relaxed);
    {
        PlanBRuntimeState &st = planBState();
        st.skip.encMiss.store(0, std::memory_order_relaxed);
        st.skip.psoNil.store(0, std::memory_order_relaxed);
        st.skip.descMiss.store(0, std::memory_order_relaxed);
        st.skip.attrMismatch.store(0, std::memory_order_relaxed);
        st.skip.lastAttrCount.store(0, std::memory_order_relaxed);
        st.skip.lastVDNil.store(0, std::memory_order_relaxed);
        st.skip.skipEmpty.store(0, std::memory_order_relaxed);
        st.skip.skipVV.store(0, std::memory_order_relaxed);
        st.skip.skipNoDepth.store(0, std::memory_order_relaxed);
        st.skip.skipTex.store(0, std::memory_order_relaxed);
        st.skip.skipBuf.store(0, std::memory_order_relaxed);
        std::lock_guard<std::recursive_mutex> lock(st.mutex);
        st.lastSkip = PlanBSkipSnapshot{};
    }
    if (mode != 0) planBClearRecordedDraws();
    planBLastSkipLogFrame().store(0xFFFFFFFFu, std::memory_order_relaxed);
    planBLastSkipLogMode().store(-999, std::memory_order_relaxed);
    NSString *line = [NSString stringWithFormat:@"[PLAN_B] mode=%d (changed from %d)", mode, prev];
    NSLog(@"%@", line);
    MRTXSessionLogAppend(line);
}

void planBRecordPipeline(id enc, id<MTLRenderPipelineState> state) {
    std::lock_guard<std::recursive_mutex> lock(planBState().mutex);
    auto &st = planBEncoders()[reinterpret_cast<uintptr_t>((__bridge void *)enc)];
    st.pso = state;
}

void planBRecordVertexBuffer(id enc, id<MTLBuffer> buffer, NSUInteger offset, NSUInteger index) {
    if (index > 1) return;
    std::lock_guard<std::recursive_mutex> lock(planBState().mutex);
    auto &st = planBEncoders()[reinterpret_cast<uintptr_t>((__bridge void *)enc)];
    if (index == 0) {
        st.vb0 = buffer;
        st.vb0Offset = offset;
        st.vb0Length = buffer ? static_cast<uint64_t>(buffer.length) : 0;
    } else {
        st.vb1 = buffer;
        st.vb1Offset = offset;
        st.vb1Length = buffer ? static_cast<uint64_t>(buffer.length) : 0;
    }
}

void planBRecordVertexBufferOffset(id enc, NSUInteger offset, NSUInteger index) {
    if (index > 1) return;
    std::lock_guard<std::recursive_mutex> lock(planBState().mutex);
    auto &st = planBEncoders()[reinterpret_cast<uintptr_t>((__bridge void *)enc)];
    if (index == 0) {
        st.vb0Offset = offset;
    } else {
        st.vb1Offset = offset;
    }
}

void planBRecordCullMode(id enc, MTLCullMode cullMode) {
    std::lock_guard<std::recursive_mutex> lock(planBState().mutex);
    auto &st = planBEncoders()[reinterpret_cast<uintptr_t>((__bridge void *)enc)];
    st.cullMode = cullMode;
}

void planBRecordFrontFacingWinding(id enc, MTLWinding winding) {
    std::lock_guard<std::recursive_mutex> lock(planBState().mutex);
    auto &st = planBEncoders()[reinterpret_cast<uintptr_t>((__bridge void *)enc)];
    st.frontFacingWinding = winding;
}

void planBRecordFragmentBuffer(id enc, id<MTLBuffer> buffer, NSUInteger offset, NSUInteger index) {
    if (index != 0) return;
    std::lock_guard<std::recursive_mutex> lock(planBState().mutex);
    auto &st = planBEncoders()[reinterpret_cast<uintptr_t>((__bridge void *)enc)];
    st.fragBuf0 = buffer;
    st.fragBuf0Offset = offset;
    st.fragBuf0Length = buffer ? static_cast<uint64_t>(buffer.length) : 0;
    st.fragBuf0IsBytes = false;
}

void planBRecordFragmentBufferOffset(id enc, NSUInteger offset, NSUInteger index) {
    if (index != 0) return;
    std::lock_guard<std::recursive_mutex> lock(planBState().mutex);
    auto &st = planBEncoders()[reinterpret_cast<uintptr_t>((__bridge void *)enc)];
    st.fragBuf0Offset = offset;
}

void planBRecordFragmentBytes(id enc, const void *bytes, NSUInteger length, NSUInteger index) {
    if (index != 0) return;
    std::lock_guard<std::recursive_mutex> lock(planBState().mutex);
    auto &st = planBEncoders()[reinterpret_cast<uintptr_t>((__bridge void *)enc)];
    st.fragBuf0 = nil;
    st.fragBuf0Offset = 0;
    st.fragBuf0Length = static_cast<uint64_t>(length);
    st.fragBuf0IsBytes = true;
    std::memset(st.fragBuf0Bytes, 0, sizeof(st.fragBuf0Bytes));
    if (bytes && length > 0) {
        std::memcpy(st.fragBuf0Bytes, bytes, std::min<size_t>(length, sizeof(st.fragBuf0Bytes)));
    }
}

void planBRecordFragmentTexture(id enc, id<MTLTexture> texture, NSUInteger index) {
    if (index >= 32) return;
    std::lock_guard<std::recursive_mutex> lock(planBState().mutex);
    auto &st = planBEncoders()[reinterpret_cast<uintptr_t>((__bridge void *)enc)];
    const uint32_t bit = 1u << index;
    if (texture) st.textureMask |= bit;
    else st.textureMask &= ~bit;
    if (index == 2) st.fragTex2 = texture;
    if (index == 0) {
        st.fragTex0 = texture;
        st.fragTex0W = texture ? static_cast<uint64_t>(texture.width) : 0;
        st.fragTex0H = texture ? static_cast<uint64_t>(texture.height) : 0;
    } else if (index == 1) {
        st.fragTex1 = texture;
        st.fragTex1W = texture ? static_cast<uint64_t>(texture.width) : 0;
        st.fragTex1H = texture ? static_cast<uint64_t>(texture.height) : 0;
    }
}

// Retain native bindings only for redirected Standard world draws.
void mrx_setDepthStencilState(id self, SEL cmd, id<MTLDepthStencilState> state) {
    if (!g_planBInDrawHook && (planBInWorld().load(std::memory_order_relaxed) || planBModeActive())) {
        const auto key = reinterpret_cast<uintptr_t>((__bridge void *)self);
        NSDictionary *values = state ? objc_getAssociatedObject(state, &dumpDepthKey) : nil;
        {
            std::lock_guard<std::recursive_mutex> lock(planBState().mutex);
            auto it = planBEncoders().find(key);
            if (it != planBEncoders().end() && (it->second.world || planBModeActive())) {
                it->second.compare = [values[@"compare"] unsignedIntValue];
                it->second.depthWrite = [values[@"write"] boolValue];
            }
        }
        if (isCapturingFrame().load(std::memory_order_acquire)) {
            std::lock_guard<std::mutex> lock(captureMutex());
            auto it = activeEncoders().find(key);
            if (it != activeEncoders().end() && it->second.worldPass)
                it->second.depthState = values ?: @{@"unavailable": @"descriptor not observed"};
        }
    }
    IMP orig = getOrigImp(self, cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, id<MTLDepthStencilState>)>(orig)(self, cmd, state);
}

static void recordWorldSampler(id self, id<MTLSamplerState> sampler, NSUInteger index) {
    if (index >= 3 || g_planBInDrawHook || !planBInWorld().load(std::memory_order_relaxed)) return;
    std::lock_guard<std::recursive_mutex> lock(planBState().mutex);
    auto it = planBEncoders().find(reinterpret_cast<uintptr_t>((__bridge void *)self));
    if (it != planBEncoders().end() && it->second.world) it->second.samplers[index] = sampler;
}

void mrx_setFragmentSampler(id self, SEL cmd, id<MTLSamplerState> sampler, NSUInteger index) {
    recordWorldSampler(self, sampler, index);
    IMP orig = getOrigImp(self, cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, id<MTLSamplerState>, NSUInteger)>(orig)(self, cmd, sampler, index);
}

void mrx_setFragmentSamplers(id self, SEL cmd, const id<MTLSamplerState> __unsafe_unretained *samplers, NSRange range) {
    if (samplers)
        for (NSUInteger i=0; i<range.length && range.location+i<3; ++i)
            recordWorldSampler(self, samplers[i], range.location+i);
    IMP orig = getOrigImp(self, cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, const id<MTLSamplerState> __unsafe_unretained *, NSRange)>(orig)(self, cmd, samplers, range);
}

void planBClearEncoder(id enc) {
    std::lock_guard<std::recursive_mutex> lock(planBState().mutex);
    planBEncoders().erase(reinterpret_cast<uintptr_t>((__bridge void *)enc));
}

void planBRecordPipelineDescriptor(MTLRenderPipelineDescriptor *desc, id<MTLRenderPipelineState> pso, id<MTLDevice> device) {
    if (!desc || !pso) return;
    if (desc.label && ([desc.label isEqualToString:@"MRTX_PlanB_RenderChunk"] ||
                       [desc.label isEqualToString:@"MRTX_PlanB_GBuffer"] ||
                       [desc.label isEqualToString:@"MRTX_PlanBDepthMerge"])) return;
    PlanBPSODescCache c{};
    c.vertexDescriptor = desc.vertexDescriptor ? [desc.vertexDescriptor copy] : nil;
    c.depthFormat = desc.depthAttachmentPixelFormat;
    c.stencilFormat = desc.stencilAttachmentPixelFormat;
    c.sampleCount = desc.rasterSampleCount;
    for (NSUInteger i = 0; i < kPlanBMaxColorAttachments; ++i) {
        MTLRenderPipelineColorAttachmentDescriptor *ca = desc.colorAttachments[i];
        if (!ca) continue;
        c.colorFormats[i] = ca.pixelFormat;
        c.blendingEnabled[i] = ca.blendingEnabled;
        c.rgbBlendOp[i] = ca.rgbBlendOperation;
        c.alphaBlendOp[i] = ca.alphaBlendOperation;
        c.srcRGBBlend[i] = ca.sourceRGBBlendFactor;
        c.dstRGBBlend[i] = ca.destinationRGBBlendFactor;
        c.srcAlphaBlend[i] = ca.sourceAlphaBlendFactor;
        c.dstAlphaBlend[i] = ca.destinationAlphaBlendFactor;
        c.writeMask[i] = ca.writeMask;
    }
    uint32_t attrCount = 0;
    if (desc.vertexDescriptor) {
        for (NSUInteger ai = 0; ai < 16; ++ai) {
            MTLVertexAttributeDescriptor *a = desc.vertexDescriptor.attributes[ai];
            if (a && a.format != MTLVertexFormatInvalid) ++attrCount;
        }
    }
    c.vertexAttrCount = attrCount;
    MTLVertexAttributeDescriptor *a0 = desc.vertexDescriptor ? desc.vertexDescriptor.attributes[0] : nil;
    MTLVertexAttributeDescriptor *a1 = desc.vertexDescriptor ? desc.vertexDescriptor.attributes[1] : nil;
    const uint32_t a0Fmt = a0 ? static_cast<uint32_t>(a0.format) : 0u;
    const uint64_t a0Off = a0 ? static_cast<uint64_t>(a0.offset) : 0u;
    const uint32_t a1Fmt = a1 ? static_cast<uint32_t>(a1.format) : 0u;
    const uint64_t a1Off = a1 ? static_cast<uint64_t>(a1.offset) : 0u;
    uint32_t streamMask = 0;
    for (NSUInteger i = 0; i < 4; ++i) {
        if (c.vertexDescriptor.attributes[i].bufferIndex == 1) streamMask |= 1u << i;
    }
    MTLVertexAttributeDescriptor *uv0 = c.vertexDescriptor.attributes[2];
    MTLVertexAttributeDescriptor *uv1 = c.vertexDescriptor.attributes[3];
    PlanBAttribute attrs[5] = {};
    for (NSUInteger i = 0; i < 5; ++i) {
        MTLVertexAttributeDescriptor *a = c.vertexDescriptor.attributes[i];
        attrs[i] = {static_cast<uint32_t>(a.format), a.offset, a.bufferIndex};
    }
    c.actorStream = planBActorStream(attrCount, c.vertexDescriptor.layouts[1].stride, attrs);
    const bool textured = attrCount == 3 && c.vertexDescriptor.layouts[1].stride == 16 &&
        (streamMask & 7u) == 7u && a0Fmt == 9 && a0Off == 12 && a1Fmt == 27 && a1Off == 0 &&
        uv0.format == MTLVertexFormatUShort2Normalized && uv0.offset == 8;
    c.isRenderChunk4Attr = c.vertexDescriptor &&
        isStandardRenderChunkVertexLayout(attrCount, a0Fmt, a0Off, a1Fmt, a1Off) &&
        planBMatchesStream(c.vertexDescriptor.layouts[1].stride, streamMask,
                           uv0.format, uv0.offset, uv1.format, uv1.offset);
    uint32_t colorCount = 0;
    for (NSUInteger i = 0; i < kPlanBMaxColorAttachments; ++i) {
        if (c.colorFormats[i] != MTLPixelFormatInvalid) ++colorCount;
    }
    if (c.isRenderChunk4Attr) c.stream = planb::Stream::Chunk;
    else if (c.actorStream) c.stream = planb::Stream::Actor;
    else if (textured) c.stream = planb::Stream::Textured;
    else if (attrCount == 2 && (streamMask & 3u) == 3u && c.vertexDescriptor.layouts[1].stride == 12 &&
             a0Fmt == 9 && a0Off == 8 && a1Fmt == 27 && a1Off == 0)
        c.stream = planb::Stream::Dome;
    else if (attrCount == 4 && a0Fmt == 27 && a0Off == 0 && attrs[0].buffer == 1 &&
             c.vertexDescriptor.layouts[1].stride == 8 && c.vertexDescriptor.layouts[2].stride == 48 &&
             c.vertexDescriptor.layouts[2].stepFunction == MTLVertexStepFunctionPerInstance &&
             c.writeMask[0] == MTLColorWriteMaskAlpha) {
        bool mask = true;
        for (unsigned i=1;i<=3;++i)
            mask &= attrs[i].buffer == 2 && attrs[i].format == 31 && attrs[i].offset == 16*(i-1);
        if (mask) c.stream = planb::Stream::CloudMask;
    }
    c.pipelineHash = hashPipelineState((__bridge const void *)pso, fromNSString(pso.label));
    c.colorAttachmentCount = colorCount;
    c.hasDepth = (desc.depthAttachmentPixelFormat != MTLPixelFormatInvalid);
    uintptr_t key = reinterpret_cast<uintptr_t>((__bridge const void *)pso);
    std::lock_guard<std::recursive_mutex> lock(planBState().mutex);
    if (device && !planBState().device) planBState().device = device;
    if (c.isRenderChunk4Attr && c.vertexDescriptor && !planBState().gbufVD) {
        planBState().gbufVD = [c.vertexDescriptor copy];
    }
    auto &chunks = planBState().chunks;
    auto old = planBState().descs.find(key);
    if (old != planBState().descs.end() &&
        (old->second.pipelineHash == chunks.solid || old->second.pipelineHash == chunks.cutout))
        chunks = {};
    planBState().descs[key] = c;
    planBState().psoCache.erase(key);
    planBState().psoFailed.erase(key);
    planBTotalPsoCached().store(static_cast<uint32_t>(planBState().psoCache.size()), std::memory_order_relaxed);
}

id<MTLRenderPipelineState> planBGetOrBuildPSO(id<MTLRenderPipelineState> origPSO, id<MTLDevice> fallbackDevice) {
    if (!origPSO) return nil;
    uintptr_t key = reinterpret_cast<uintptr_t>((__bridge const void *)origPSO);
    PlanBRuntimeState &st = planBState();
    std::lock_guard<std::recursive_mutex> lock(st.mutex);
    if (!st.device && fallbackDevice) st.device = fallbackDevice;
    auto dit = st.descs.find(key);
    if (dit == st.descs.end() || !dit->second.isRenderChunk4Attr) return nil;
    auto pit = st.psoCache.find(key);
    if (pit != st.psoCache.end()) return pit->second;
    if (st.psoFailed.count(key)) return nil;
    PlanBPSODescCache cached = dit->second;
    if (!st.device) {
        st.psoFailed.insert(key);
        return nil;
    }
    if (!st.library) {
        if (st.libraryFailed) {
            st.psoFailed.insert(key);
            return nil;
        }
        NSError *err = nil;
        MTLCompileOptions *opts = [[MTLCompileOptions alloc] init];
        opts.fastMathEnabled = YES;
        NSString *src = [NSString stringWithUTF8String:metalrtx::kPlanBRenderChunkMSL];
        st.library = [st.device newLibraryWithSource:src options:opts error:&err];
        if (!st.library) {
            st.libraryFailed = true;
            planBPsoCompileStatus().store(-1, std::memory_order_relaxed);
            NSString *line = [NSString stringWithFormat:@"[PLAN_B_COMPILE] MSL compile failed: %@", err.localizedDescription ?: @"unknown"];
            NSLog(@"%@", line);
            MRTXSessionLogAppend(line);
            st.psoFailed.insert(key);
            return nil;
        }
        st.vs = [st.library newFunctionWithName:@"planb_renderchunk_vs"];
        st.fs = [st.library newFunctionWithName:@"planb_renderchunk_fs"];
        if (!st.vs || !st.fs) {
            st.libraryFailed = true;
            planBPsoCompileStatus().store(-1, std::memory_order_relaxed);
            NSString *line = @"[PLAN_B_COMPILE] Missing planb_renderchunk_vs/planb_renderchunk_fs entry points";
            NSLog(@"%@", line);
            MRTXSessionLogAppend(line);
            st.psoFailed.insert(key);
            return nil;
        }
    }
    MTLRenderPipelineDescriptor *pd = [[MTLRenderPipelineDescriptor alloc] init];
    pd.label = @"MRTX_PlanB_RenderChunk";
    pd.vertexFunction = st.vs;
    pd.fragmentFunction = st.fs;
    pd.vertexDescriptor = cached.vertexDescriptor;
    pd.depthAttachmentPixelFormat = cached.depthFormat;
    pd.stencilAttachmentPixelFormat = cached.stencilFormat;
    pd.rasterSampleCount = cached.sampleCount;
    for (NSUInteger i = 0; i < kPlanBMaxColorAttachments; ++i) {
        MTLRenderPipelineColorAttachmentDescriptor *ca = pd.colorAttachments[i];
        if (!ca) continue;
        ca.pixelFormat = cached.colorFormats[i];
        ca.blendingEnabled = cached.blendingEnabled[i];
        ca.rgbBlendOperation = cached.rgbBlendOp[i];
        ca.alphaBlendOperation = cached.alphaBlendOp[i];
        ca.sourceRGBBlendFactor = cached.srcRGBBlend[i];
        ca.destinationRGBBlendFactor = cached.dstRGBBlend[i];
        ca.sourceAlphaBlendFactor = cached.srcAlphaBlend[i];
        ca.destinationAlphaBlendFactor = cached.dstAlphaBlend[i];
        ca.writeMask = cached.writeMask[i];
    }
    NSError *err = nil;
    id<MTLRenderPipelineState> bp = [st.device newRenderPipelineStateWithDescriptor:pd error:&err];
    if (!bp) {
        planBPsoCompileStatus().store(-1, std::memory_order_relaxed);
        NSString *line = [NSString stringWithFormat:@"[PLAN_B_COMPILE] PSO build failed: %@", err.localizedDescription ?: @"unknown"];
        NSLog(@"%@", line);
        MRTXSessionLogAppend(line);
        st.psoFailed.insert(key);
        return nil;
    }
    st.psoCache[key] = bp;
    const uint32_t cacheCount = static_cast<uint32_t>(st.psoCache.size());
    planBTotalPsoCached().store(cacheCount, std::memory_order_relaxed);
    planBPsoCompileStatus().store(1, std::memory_order_relaxed);
    {
        MTLVertexDescriptor *origVD = cached.vertexDescriptor;
        auto attrFmt = [&](NSUInteger i) -> unsigned long {
            MTLVertexAttributeDescriptor *a = origVD ? origVD.attributes[i] : nil;
            return a ? static_cast<unsigned long>(a.format) : 0ul;
        };
        auto attrOff = [&](NSUInteger i) -> unsigned long {
            MTLVertexAttributeDescriptor *a = origVD ? origVD.attributes[i] : nil;
            return a ? static_cast<unsigned long>(a.offset) : 0ul;
        };
        auto attrBuf = [&](NSUInteger i) -> unsigned long {
            MTLVertexAttributeDescriptor *a = origVD ? origVD.attributes[i] : nil;
            return a ? static_cast<unsigned long>(a.bufferIndex) : 0ul;
        };
        auto attrStride = [&](NSUInteger i) -> unsigned long {
            MTLVertexAttributeDescriptor *a = origVD ? origVD.attributes[i] : nil;
            if (!a || !origVD || a.bufferIndex >= 31) return 0ul;
            MTLVertexBufferLayoutDescriptor *l = origVD.layouts[a.bufferIndex];
            return l ? static_cast<unsigned long>(l.stride) : 0ul;
        };
        NSString *line = [NSString stringWithFormat:
            @"[PLAN_B_PSO] built RenderChunk PSO cache=%u status=1 attrs=[0:f%lu@%lu/b%lu/s%lu 1:f%lu@%lu/b%lu/s%lu 2:f%lu@%lu/b%lu/s%lu 3:f%lu@%lu/b%lu/s%lu]",
            cacheCount,
            attrFmt(0), attrOff(0), attrBuf(0), attrStride(0),
            attrFmt(1), attrOff(1), attrBuf(1), attrStride(1),
            attrFmt(2), attrOff(2), attrBuf(2), attrStride(2),
            attrFmt(3), attrOff(3), attrBuf(3), attrStride(3)];
        NSLog(@"%@", line);
        MRTXSessionLogAppend(line);
    }
    return bp;
}

void planBUpdateFallbackSunWorld() {
    const int timeOverride = MetalRTXMenuGetSettings().timeOverride;
    float worldTime = 6000.0f;
    {
        std::lock_guard<std::mutex> lock(renderMutex());
        LiveEnvTracker &env = envTracker();
        switch (timeOverride) {
            case 1:  worldTime = 6000.0f; break;
            case 2:  worldTime = 12450.0f; break;
            case 3:  worldTime = 18000.0f; break;
            default: if (env.lastSolarTicks >= 0.f) worldTime = env.lastSolarTicks; break;
        }
    }
    MRTXCompiledPack *pack = [[MRTXPackManager shared] currentCompiledPack];
    float direction[3];
    planBSunWorld(planBSunAngle(worldTime), pack.sunPathRotation, direction);
    planBFallbackSunX().store(direction[0], std::memory_order_relaxed);
    planBFallbackSunY().store(direction[1], std::memory_order_relaxed);
    planBFallbackSunZ().store(direction[2], std::memory_order_relaxed);
}

size_t planBResolveSunDir(const PlanBEncoderState &snap, float out[4]) {
    const uint8_t *base = nullptr;
    uint64_t avail = 0;
    if (snap.fragBuf0IsBytes) {
        base = snap.fragBuf0Bytes;
        avail = std::min<uint64_t>(snap.fragBuf0Length, sizeof(snap.fragBuf0Bytes));
    } else {
        id<MTLBuffer> b = snap.fragBuf0;
        if (b && b.storageMode != MTLStorageModePrivate && b.contents && b.length >= snap.fragBuf0Offset) {
            base = static_cast<const uint8_t *>(b.contents) + snap.fragBuf0Offset;
            avail = static_cast<uint64_t>(b.length - snap.fragBuf0Offset);
        }
    }
    auto tryReadUnitSunDir = [&](size_t off) -> bool {
        if (!base || avail < off + 16) return false;
        float raw[4] = {0.0f, 0.0f, 0.0f, 0.0f};
        std::memcpy(raw, base + off, 16);
        // Reject RGBA/roughness vectors (e.g. [0.5,0.5,0.5,0.5]) and non-unit FogAndDistanceControl.
        if (!std::isfinite(raw[3]) || std::fabs(raw[3]) > 0.01f) return false;
        float sx = -raw[0];
        float sy = -raw[1];
        float sz = -raw[2];
        float lenSq = sx * sx + sy * sy + sz * sz;
        if (!std::isfinite(lenSq) || lenSq < 0.90f || lenSq > 1.10f) return false;
        if (sy <= 0.0f) return false;
        float inv = 1.0f / std::sqrt(lenSq);
        out[0] = sx * inv;
        out[1] = sy * inv;
        out[2] = sz * inv;
        out[3] = 0.0f;
        return true;
    };
    // The 1040-byte Standard 26.70 layout stores LightWorldSpaceDirection at 0x060.
    if (tryReadUnitSunDir(kPlanBFragOffLightDir1040)) return kPlanBFragOffLightDir1040;
    out[0] = planBFallbackSunX().load(std::memory_order_relaxed);
    out[1] = planBFallbackSunY().load(std::memory_order_relaxed);
    out[2] = planBFallbackSunZ().load(std::memory_order_relaxed);
    out[3] = 0.0f;
    return 0;
}

// Debug draws run before post-processing, so compute sunPosition from the
// shared Java orbit and this draw's live u_view rather than a previous view.
static void planBDrawSun(const PlanBEncoderState &snap, float out[4]) {
    float world[] = {planBFallbackSunX().load(std::memory_order_relaxed),
                     planBFallbackSunY().load(std::memory_order_relaxed),
                     planBFallbackSunZ().load(std::memory_order_relaxed)};
    id<MTLBuffer> buffer = snap.vb0;
    if (buffer && buffer.storageMode != MTLStorageModePrivate && buffer.contents &&
        snap.vb0Offset <= buffer.length && buffer.length - snap.vb0Offset >= kPlanBVertOffView + 64) {
        float view[16];
        std::memcpy(view, static_cast<const uint8_t *>(buffer.contents) + snap.vb0Offset + kPlanBVertOffView, sizeof(view));
        float position[3];
        for (int i = 0; i < 3; ++i)
            position[i] = 100.f * (view[i] * world[0] + view[4+i] * world[1] + view[8+i] * world[2]);
        if (planb::unitSun(position, out)) return;
    }
    // A private vertex buffer cannot be read from the CPU. Prefer the latest
    // validated view when available.
    PlanBLiveCameraFrame camera{};
    if (planBCopyRecentLiveCamera(camera)) {
        const float *v = camera.mats.viewMat;
        float position[3];
        for (int i = 0; i < 3; ++i) position[i] = v[i]*world[0] + v[4+i]*world[1] + v[8+i]*world[2];
        if (planb::unitSun(position, out)) return;
    }
    planBResolveSunDir(snap, out);
}

void planBMaybeEmitTelemetry(int mode, const float sunDir[4]) {
    uint32_t fc = frameCounter().load(std::memory_order_relaxed);
    uint32_t last = planBLastTelemetryFrame().load(std::memory_order_relaxed);
    const int lastMode = planBLastTelemetryMode().load(std::memory_order_relaxed);
    bool due = (last == 0xFFFFFFFFu) || (lastMode != mode) || (fc >= last + 120u);
    if (!due) return;
    if (!planBLastTelemetryFrame().compare_exchange_strong(last, fc)) return;
    planBLastTelemetryMode().store(mode, std::memory_order_relaxed);
    size_t cacheSize = 0;
    {
        std::lock_guard<std::recursive_mutex> lock(planBState().mutex);
        cacheSize = planBState().psoCache.size();
    }
    uint64_t hooked = planBHookedDraws().load(std::memory_order_relaxed);
    uint64_t skipped = planBSkippedDraws().load(std::memory_order_relaxed);
    uint32_t frameHooked = planBLastFrameHookedDraws().load(std::memory_order_relaxed);
    uint32_t psoCached = planBTotalPsoCached().load(std::memory_order_relaxed);
    int32_t psoStatus = planBPsoCompileStatus().load(std::memory_order_relaxed);
    char line[320];
    std::snprintf(line, sizeof(line),
                  "[PLAN_B] mode=%d hookedDraws=%llu frameHooked=%u skippedDraws=%llu psoCacheSize=%zu psoCached=%u psoStatus=%d sunDir=(%.3f,%.3f,%.3f)",
                  mode,
                  (unsigned long long)hooked,
                  frameHooked,
                  (unsigned long long)skipped,
                  cacheSize,
                  psoCached,
                  (int)psoStatus,
                  sunDir[0], sunDir[1], sunDir[2]);
    NSString *msg = [NSString stringWithUTF8String:line];
    if (msg) {
        NSLog(@"%@", msg);
        MRTXSessionLogAppend(msg);
    }
}

const char *planBTopSkipReason(const PlanBSkipSnapshot &s) {
    const char *reason = "none";
    uint32_t top = 0;
    auto pick = [&](const char *name, uint32_t count) {
        if (count > top) {
            top = count;
            reason = name;
        }
    };
    pick("encMiss", s.encMiss);
    pick("psoNil", s.psoNil);
    pick("descMiss", s.descMiss);
    pick("attrMismatch", s.attrMismatch);
    pick("empty", s.skipEmpty);
    pick("vv", s.skipVV);
    pick("noDepth", s.skipNoDepth);
    pick("tex", s.skipTex);
    pick("buf", s.skipBuf);
    return reason;
}

PlanBSkipSnapshot planBSnapshotFrameSkip() {
    PlanBSkipSnapshot snap;
    PlanBRuntimeState &st = planBState();
    snap.encMiss = st.skip.encMiss.exchange(0, std::memory_order_relaxed);
    snap.psoNil = st.skip.psoNil.exchange(0, std::memory_order_relaxed);
    snap.descMiss = st.skip.descMiss.exchange(0, std::memory_order_relaxed);
    snap.attrMismatch = st.skip.attrMismatch.exchange(0, std::memory_order_relaxed);
    snap.lastAttrCount = st.skip.lastAttrCount.load(std::memory_order_relaxed);
    snap.lastVDNil = (st.skip.lastVDNil.load(std::memory_order_relaxed) != 0);
    snap.skipEmpty = st.skip.skipEmpty.exchange(0, std::memory_order_relaxed);
    snap.skipVV = st.skip.skipVV.exchange(0, std::memory_order_relaxed);
    snap.skipNoDepth = st.skip.skipNoDepth.exchange(0, std::memory_order_relaxed);
    snap.skipTex = st.skip.skipTex.exchange(0, std::memory_order_relaxed);
    snap.skipBuf = st.skip.skipBuf.exchange(0, std::memory_order_relaxed);
    {
        std::lock_guard<std::recursive_mutex> lock(st.mutex);
        snap.descCount = static_cast<uint32_t>(st.descs.size());
        st.lastSkip = snap;
    }
    return snap;
}

void planBMaybeEmitSkipDiagnostics(int mode, uint32_t frameHooked, uint32_t presentFrame,
                                   const PlanBSkipSnapshot &snap) {
    if (mode < 1 || mode > 3 || frameHooked != 0) return;
    uint32_t last = planBLastSkipLogFrame().load(std::memory_order_relaxed);
    const int lastMode = planBLastSkipLogMode().load(std::memory_order_relaxed);
    const bool due = (last == 0xFFFFFFFFu) || (lastMode != mode) || (presentFrame >= last + 120u);
    if (!due) return;
    if (!planBLastSkipLogFrame().compare_exchange_strong(last, presentFrame)) return;
    planBLastSkipLogMode().store(mode, std::memory_order_relaxed);
    char line[512];
    std::snprintf(line, sizeof(line),
                  "[PLAN_B_SKIP] descs=%u encMiss=%u psoNil=%u descMiss=%u attrMismatch=%u(lastAttr=%u,vdNil=%u) empty=%u vv=%u noDepth=%u tex=%u buf=%u",
                  snap.descCount,
                  snap.encMiss,
                  snap.psoNil,
                  snap.descMiss,
                  snap.attrMismatch,
                  snap.lastAttrCount,
                  snap.lastVDNil ? 1u : 0u,
                  snap.skipEmpty,
                  snap.skipVV,
                  snap.skipNoDepth,
                  snap.skipTex,
                  snap.skipBuf);
    NSString *msg = [NSString stringWithUTF8String:line];
    if (msg) {
        NSLog(@"%@", msg);
        MRTXSessionLogAppend(msg);
    }
}

bool planBCopyRecentLiveCamera(PlanBLiveCameraFrame &out) {
    const uint32_t curFrameId = planBPresentFrameCounter().load(std::memory_order_relaxed);
    std::lock_guard<std::mutex> lock(planBCameraMutex());
    const PlanBLiveCameraFrame &st = planBLiveCameraState();
    if (!st.valid || curFrameId < st.frameId || (curFrameId - st.frameId) > 1u) {
        return false;
    }
    out = st;
    return true;
}

void planBTryCaptureLiveCamera(const PlanBEncoderState &snap, uint32_t curFrameId) {
    id<MTLBuffer> vb0 = snap.vb0;
    if (!vb0 || vb0.storageMode == MTLStorageModePrivate) return;
    const uint64_t bufLen = static_cast<uint64_t>(vb0.length);
    const uint64_t bufOff = static_cast<uint64_t>(snap.vb0Offset);
    if (bufOff > bufLen || (bufLen - bufOff) < kPlanBVertMinBytes) return;
    const void *contents = vb0.contents;
    if (!contents) return;

    float tmp[kPlanBVertMinFloats];
    std::memcpy(tmp, static_cast<const uint8_t *>(contents) + bufOff, kPlanBVertMinBytes);

    PlanBCameraMatrices mats{};
    if (!planBExtractLiveCamera(tmp, kPlanBVertMinFloats, mats)) return;

    {
        std::lock_guard<std::mutex> lock(planBCameraMutex());
        PlanBLiveCameraFrame &st = planBLiveCameraState();
        st.mats = mats;
        st.time = tmp[3];
        std::memcpy(st.fog, tmp + 0x80/sizeof(float), sizeof(st.fog));
        const bool continuous = st.positionValid && curFrameId == st.frameId + 1u;
        st.sectionRelative = !planb::validCamera(tmp) || (tmp[0] == 0.f && tmp[1] == 0.f && tmp[2] == 0.f);
        if (!st.sectionRelative) {
            std::memcpy(st.position, tmp, sizeof(st.position));
            st.positionValid = true;
        } else {
            st.positionValid = planBSectionCamera(tmp + kPlanBVertOffMV / sizeof(float), mats.viewInv,
                                                  continuous ? st.position : nullptr, st.position);
        }
        st.frameId = curFrameId;
        st.valid = true;
    }
    planBCamLastCapturedFrame().store(curFrameId, std::memory_order_release);
}

void planBClearRecordedDraws() {
    std::lock_guard<std::mutex> lock(planBRecordedDrawsMutex());
    planBRecordedDrawsVec().clear();
    planBRecordedSkippedNoTex().store(0, std::memory_order_relaxed);
}

std::vector<PlanBRecordedDraw> planBTakeRecordedDraws(uint32_t *outSkippedNoTex) {
    std::vector<PlanBRecordedDraw> out;
    {
        std::lock_guard<std::mutex> lock(planBRecordedDrawsMutex());
        out.swap(planBRecordedDrawsVec());
    }
    const uint32_t skipped = planBRecordedSkippedNoTex().exchange(0, std::memory_order_relaxed);
    if (outSkippedNoTex) *outSkippedNoTex = skipped;
    return out;
}

void planBMaybeEmitGBufTelemetry(bool enabled,
                                 uint32_t opCount,
                                 uint32_t atCount,
                                 uint32_t trCount,
                                 uint32_t skippedNoTex,
                                 bool depthSync) {
    const uint32_t fc = planBPresentFrameCounter().load(std::memory_order_relaxed);
    uint32_t last = planBLastGBufLogFrame().load(std::memory_order_relaxed);
    const int lastEn = planBLastGBufLogEnabled().load(std::memory_order_relaxed);
    const int curEn = enabled ? 1 : 0;
    const bool due = (last == 0xFFFFFFFFu) || (lastEn != curEn) || (fc >= last + 120u);
    if (!due) return;
    if (!planBLastGBufLogFrame().compare_exchange_strong(last, fc)) return;
    planBLastGBufLogEnabled().store(curEn, std::memory_order_relaxed);
    char line[256];
    std::snprintf(line, sizeof(line),
                  "PLANB_GBUF: enabled=%d draws=%u (op=%u at=%u tr=%u) skippedNoTex=%u depthSync=%d",
                  curEn,
                  opCount + atCount + trCount,
                  opCount,
                  atCount,
                  trCount,
                  skippedNoTex,
                  depthSync ? 1 : 0);
    NSString *msg = [NSString stringWithUTF8String:line];
    if (msg) {
        NSLog(@"%@", msg);
        MRTXSessionLogAppend(msg);
    }
}

std::atomic<uint32_t> &univLastGBufLogFrame() { static auto *v = new std::atomic<uint32_t>(0xFFFFFFFFu); return *v; }
std::atomic<int> &univLastGBufLogEnabled() { static auto *v = new std::atomic<int>(-1); return *v; }

void univMaybeEmitGBufTelemetry(bool enabled,
                                uint32_t terrainCount,
                                uint32_t waterCount,
                                uint32_t skippedNoTex,
                                bool depthSync,
                                uint32_t persistMask) {
    const uint32_t fc = planBPresentFrameCounter().load(std::memory_order_relaxed);
    uint32_t last = univLastGBufLogFrame().load(std::memory_order_relaxed);
    const int lastEn = univLastGBufLogEnabled().load(std::memory_order_relaxed);
    const int curEn = enabled ? 1 : 0;
    const bool due = (last == 0xFFFFFFFFu) || (lastEn != curEn) || (fc >= last + 120u);
    if (!due) return;
    if (!univLastGBufLogFrame().compare_exchange_strong(last, fc)) return;
    univLastGBufLogEnabled().store(curEn, std::memory_order_relaxed);
    char line[256];
    std::snprintf(line, sizeof(line),
                  "UNIV_GBUF: enabled=%d terrain=%u water=%u skippedNoTex=%u depthSync=%d persistMask=0x%04x",
                  curEn, terrainCount, waterCount, skippedNoTex, depthSync ? 1 : 0, persistMask);
    NSString *msg = [NSString stringWithUTF8String:line];
    if (msg) {
        NSLog(@"[MetalRTX] %@", msg);
        MRTXSessionLogAppend(msg);
    }
}

id<MTLRenderPipelineState> planBEnsureGBufferPSO(id<MTLDevice> fallbackDevice,
                                                 id<MTLTexture> __strong const *targets) {
    PlanBRuntimeState &st = planBState();
    std::lock_guard<std::recursive_mutex> lock(st.mutex);
    if (!st.device && fallbackDevice) st.device = fallbackDevice;
    const uint64_t key = planBMRTKey(targets);
    if (st.gbufMRTKey != key) {
        st.gbufMRTKey = key;
        st.gbufPSO = nil;
        st.gbufPSOFailed = false;
    }
    if (st.gbufPSO) return st.gbufPSO;
    if (st.gbufPSOFailed || !st.device) return nil;
    if (!st.gbufLibrary) {
        if (st.gbufLibraryFailed) return nil;
        NSError *err = nil;
        MTLCompileOptions *opts = [[MTLCompileOptions alloc] init];
        opts.fastMathEnabled = YES;
        NSString *src = [NSString stringWithUTF8String:metalrtx::kPlanBGBufferMSL];
        st.gbufLibrary = [st.device newLibraryWithSource:src options:opts error:&err];
        if (!st.gbufLibrary) {
            st.gbufLibraryFailed = true;
            st.gbufPSOFailed = true;
            NSString *line = [NSString stringWithFormat:@"[PLAN_B_GBUF_COMPILE] MSL compile failed: %@", err.localizedDescription ?: @"unknown"];
            NSLog(@"%@", line);
            MRTXSessionLogAppend(line);
            return nil;
        }
        st.gbufVS = [st.gbufLibrary newFunctionWithName:@"planb_gbuffer_vs"];
        st.gbufFS = [st.gbufLibrary newFunctionWithName:@"planb_gbuffer_fs"];
        if (!st.gbufVS || !st.gbufFS) {
            st.gbufLibraryFailed = true;
            st.gbufPSOFailed = true;
            NSString *line = @"[PLAN_B_GBUF_COMPILE] Missing planb_gbuffer_vs/planb_gbuffer_fs entry points";
            NSLog(@"%@", line);
            MRTXSessionLogAppend(line);
            return nil;
        }
    }
    MTLVertexDescriptor *vd = st.gbufVD;
    if (!vd) {
        // Verified Standard Bedrock 26.70 RenderChunk vertex layout (stride 20, bufferIndex 1).
        vd = [[MTLVertexDescriptor alloc] init];
        vd.attributes[0].format = MTLVertexFormatUChar4Normalized;
        vd.attributes[0].offset = 8;
        vd.attributes[0].bufferIndex = 1;
        vd.attributes[1].format = MTLVertexFormatHalf4;
        vd.attributes[1].offset = 0;
        vd.attributes[1].bufferIndex = 1;
        vd.attributes[2].format = MTLVertexFormatUShort2Normalized;
        vd.attributes[2].offset = 12;
        vd.attributes[2].bufferIndex = 1;
        vd.attributes[3].format = MTLVertexFormatUShort2Normalized;
        vd.attributes[3].offset = 16;
        vd.attributes[3].bufferIndex = 1;
        vd.layouts[1].stride = 20;
        vd.layouts[1].stepFunction = MTLVertexStepFunctionPerVertex;
        vd.layouts[1].stepRate = 1;
    }
    MTLRenderPipelineDescriptor *pd = [[MTLRenderPipelineDescriptor alloc] init];
    pd.label = @"MRTX_PlanB_GBuffer";
    pd.vertexFunction = st.gbufVS;
    pd.fragmentFunction = st.gbufFS;
    pd.vertexDescriptor = vd;
    planBSetMRTFormats(pd, targets);
    pd.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
    NSError *err = nil;
    st.gbufPSO = [st.device newRenderPipelineStateWithDescriptor:pd error:&err];
    if (!st.gbufPSO) {
        st.gbufPSOFailed = true;
        NSString *line = [NSString stringWithFormat:@"[PLAN_B_GBUF_COMPILE] PSO build failed: %@", err.localizedDescription ?: @"unknown"];
        NSLog(@"%@", line);
        MRTXSessionLogAppend(line);
        return nil;
    }
    NSString *line = [NSString stringWithFormat:@"[PLAN_B_GBUF_PSO] MRT=%016llx depth=D32F", (unsigned long long)key];
    NSLog(@"%@", line);
    MRTXSessionLogAppend(line);
    return st.gbufPSO;
}

BOOL encodePlanBGBufferReplay(id<MTLCommandBuffer> cmdBuf,
                              const metalrtx::MRTXSynthGBufferUniforms &su,
                              const std::vector<PlanBRecordedDraw> &draws,
                              id<MTLTexture> outScene,
                              id<MTLTexture> outLightmap,
                              id<MTLTexture> outNormal,
                              id<MTLTexture> outMaterial,
                              uint32_t *outOpCount,
                              uint32_t *outAtCount,
                              uint32_t *outTrCount,
                              BOOL *outDepthSynced) {
    if (outOpCount) *outOpCount = 0;
    if (outAtCount) *outAtCount = 0;
    if (outTrCount) *outTrCount = 0;
    if (outDepthSynced) *outDepthSynced = NO;
    MRTXRenderResources *res = g_res;
    if (!cmdBuf || !res || !res.planBDepthTex || !res.planBDepthWriteState ||
        !res.synthDiscardTex || !res.worldDepth || !outScene || draws.empty()) {
        return NO;
    }

    uint32_t opCount = 0;
    uint32_t atCount = 0;
    uint32_t trCount = 0;
    for (const PlanBRecordedDraw &d : draws) {
        if (!d.vb0 || !d.vb1 || !d.indexBuffer || !d.tex1 || d.indexCount == 0) continue;
        if (d.route == planb::Route::Water) ++trCount;
        else if (d.route == planb::Route::Cutout) ++atCount;
        else ++opCount;
    }
    if (outOpCount) *outOpCount = opCount;
    if (outAtCount) *outAtCount = atCount;
    if (outTrCount) *outTrCount = trCount;
    if (opCount + atCount + trCount == 0) return NO;

    id<MTLTexture> colorArr[4] = {outScene, outLightmap, outNormal, outMaterial};
    id<MTLRenderPipelineState> planBPso = planBEnsureGBufferPSO(cmdBuf.device, colorArr);
    if (!planBPso) return NO;

    SEL encSel = @selector(renderCommandEncoderWithDescriptor:);
    IMP origEncImp = getOrigImp(cmdBuf, encSel);
    if (!origEncImp) return NO;


    PlanBDrawHookGuard guard;

    auto replayList = [&](id<MTLRenderCommandEncoder> enc, bool wantWater) {
        [enc setRenderPipelineState:planBPso];
        [enc setDepthStencilState:res.planBDepthWriteState];
        id<MTLTexture> preWaterTex = res.opaqueDepthTex ?: res.depthWhiteTex;
        if (preWaterTex) [enc setFragmentTexture:preWaterTex atIndex:2];
        [enc setFragmentTexture:res.worldDepth atIndex:3];
        MTLCullMode curCull = static_cast<MTLCullMode>(0xFF);
        MTLWinding curWinding = static_cast<MTLWinding>(0xFF);
        id<MTLBuffer> curVB0 = nil;
        NSUInteger curVB0Off = 0;
        id<MTLBuffer> curVB1 = nil;
        NSUInteger curVB1Off = 0;
        id<MTLTexture> curTex0 = nil;
        id<MTLTexture> curTex1 = nil;
        uint32_t curPassKind = 0xFFFFFFFFu;

        for (const PlanBRecordedDraw &d : draws) {
            if (!d.vb0 || !d.vb1 || !d.indexBuffer || !d.tex1 || d.indexCount == 0) continue;
            const bool isWater = (d.route == planb::Route::Water);
            if (isWater != wantWater) continue;

            if (d.cullMode != curCull) {
                [enc setCullMode:d.cullMode];
                curCull = d.cullMode;
            }
            if (d.frontFacingWinding != curWinding) {
                [enc setFrontFacingWinding:d.frontFacingWinding];
                curWinding = d.frontFacingWinding;
            }
            if (d.vb0 != curVB0) {
                [enc setVertexBuffer:d.vb0 offset:d.vb0Offset atIndex:0];
                curVB0 = d.vb0;
                curVB0Off = d.vb0Offset;
            } else if (d.vb0Offset != curVB0Off) {
                [enc setVertexBufferOffset:d.vb0Offset atIndex:0];
                curVB0Off = d.vb0Offset;
            }
            if (d.vb1 != curVB1) {
                [enc setVertexBuffer:d.vb1 offset:d.vb1Offset atIndex:1];
                curVB1 = d.vb1;
                curVB1Off = d.vb1Offset;
            } else if (d.vb1Offset != curVB1Off) {
                [enc setVertexBufferOffset:d.vb1Offset atIndex:1];
                curVB1Off = d.vb1Offset;
            }
            id<MTLTexture> t0Bind = d.tex0 ?: res.shadowWhiteTex;
            if (t0Bind && t0Bind != curTex0) {
                [enc setFragmentTexture:t0Bind atIndex:0];
                curTex0 = t0Bind;
            }
            if (d.tex1 != curTex1) {
                [enc setFragmentTexture:d.tex1 atIndex:1];
                curTex1 = d.tex1;
            }
            if (static_cast<uint8_t>(d.route) != curPassKind) {
                metalrtx::PlanBGBufferUniforms gu{};
                gu.alphaRef = isWater ? 0.05f : (d.route == planb::Route::Cutout ? 0.5f : 0.0f);
                gu.passKind = static_cast<uint32_t>(d.route);
                gu.lightmapChannelsMode = su.lightmapChannelsMode;
                gu.normalEncodingMode = su.normalEncodingMode;
                gu.nearPlane = su.nearPlane;
                gu.farPlane = su.farPlane;
                gu.isDepthReversed = su.isDepthReversed;
                gu.pad = 0.0f;
                [enc setFragmentBytes:&gu length:sizeof(gu) atIndex:0];
                curPassKind = static_cast<uint8_t>(d.route);
            }
            switch (static_cast<PlanBIndexedDrawKind>(d.drawKind)) {
                case PlanBIndexedDrawKind::kPlain:
                    [enc drawIndexedPrimitives:d.primitiveType
                                    indexCount:d.indexCount
                                     indexType:d.indexType
                                   indexBuffer:d.indexBuffer
                             indexBufferOffset:d.indexBufferOffset];
                    break;
                case PlanBIndexedDrawKind::kInst:
                    [enc drawIndexedPrimitives:d.primitiveType
                                    indexCount:d.indexCount
                                     indexType:d.indexType
                                   indexBuffer:d.indexBuffer
                             indexBufferOffset:d.indexBufferOffset
                                 instanceCount:d.instanceCount];
                    break;
                case PlanBIndexedDrawKind::kInstBase:
                    [enc drawIndexedPrimitives:d.primitiveType
                                    indexCount:d.indexCount
                                     indexType:d.indexType
                                   indexBuffer:d.indexBuffer
                             indexBufferOffset:d.indexBufferOffset
                                 instanceCount:d.instanceCount
                                    baseVertex:d.baseVertex
                                  baseInstance:d.baseInstance];
                    break;
            }
        }
    };

    // Pass 1: Clear dedicated D32F depth to 1.0 and replay Opaque + AlphaTest draws over SynthGBuffer sky/entities.
    {
        MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
        for (NSUInteger i = 0; i < 4; ++i) {
            rpd.colorAttachments[i].texture = colorArr[i];
            rpd.colorAttachments[i].loadAction = MTLLoadActionLoad;
            rpd.colorAttachments[i].storeAction = MTLStoreActionStore;
        }
        rpd.depthAttachment.texture = res.planBDepthTex;
        rpd.depthAttachment.loadAction = MTLLoadActionClear;
        rpd.depthAttachment.clearDepth = 1.0;
        rpd.depthAttachment.storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> enc =
            reinterpret_cast<id<MTLRenderCommandEncoder> (*)(id, SEL, MTLRenderPassDescriptor *)>(origEncImp)(cmdBuf, encSel, rpd);
        if (!enc) return NO;
        enc.label = @"MRTX_PlanBGBufferPass";
        if (opCount + atCount > 0) {
            replayList(enc, false);
        }
        [enc endEncoding];
        recordPassGraphDescriptor(rpd, @"MRTX_PlanBGBufferPass", nil, true, static_cast<uint32_t>(opCount + atCount));
    }

    // Step 2: Copy pre-water opaque D32F depth into opaqueDepthTex (depthtex1, R32Float) before water replay.
    if (res.opaqueDepthTex && res.depthCopyPSO) {
        metalrtx::PostProcessUniforms dummy{};
        encodeFullscreenPass(cmdBuf, res.opaqueDepthTex, res.depthCopyPSO,
                             res.planBDepthTex, nil, nil,
                             res.linearSampler, res.nearestSampler, dummy, @"MRTX_PlanBOpaqueDepthCopy");
    }

    // Pass 3: Replay Water/Translucent draws (overwriting colortex0..3 with water albedo/lm/normal/matId=6 and water depth).
    if (trCount > 0) {
        MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
        for (NSUInteger i = 0; i < 4; ++i) {
            rpd.colorAttachments[i].texture = colorArr[i];
            rpd.colorAttachments[i].loadAction = MTLLoadActionLoad;
            rpd.colorAttachments[i].storeAction = MTLStoreActionStore;
        }
        rpd.depthAttachment.texture = res.planBDepthTex;
        rpd.depthAttachment.loadAction = MTLLoadActionLoad;
        rpd.depthAttachment.storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> enc =
            reinterpret_cast<id<MTLRenderCommandEncoder> (*)(id, SEL, MTLRenderPassDescriptor *)>(origEncImp)(cmdBuf, encSel, rpd);
        if (enc) {
            enc.label = @"MRTX_PlanBGBufferWaterPass";
            replayList(enc, true);
            [enc endEncoding];
            recordPassGraphDescriptor(rpd, @"MRTX_PlanBGBufferWaterPass", nil, true, static_cast<uint32_t>(trCount));
        }
    }

    // Step 4: Merge min(planBDepth, worldDepth) into planBSyncedDepthTex (D32F) for composite depthtex0.
    if (res.planBSyncedDepthTex && res.planBDepthMergePSO && res.planBDepthMergeState) {
        MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
        rpd.colorAttachments[0].texture = nil;
        rpd.depthAttachment.texture = res.planBSyncedDepthTex;
        rpd.depthAttachment.loadAction = MTLLoadActionClear;
        rpd.depthAttachment.clearDepth = 1.0;
        rpd.depthAttachment.storeAction = MTLStoreActionStore;
        rpd.renderTargetWidth = res.planBSyncedDepthTex.width;
        rpd.renderTargetHeight = res.planBSyncedDepthTex.height;
        id<MTLRenderCommandEncoder> enc =
            reinterpret_cast<id<MTLRenderCommandEncoder> (*)(id, SEL, MTLRenderPassDescriptor *)>(origEncImp)(cmdBuf, encSel, rpd);
        if (enc) {
            enc.label = @"MRTX_PlanBDepthMerge";
            [enc setRenderPipelineState:res.planBDepthMergePSO];
            [enc setDepthStencilState:res.planBDepthMergeState];
            [enc setCullMode:MTLCullModeNone];
            [enc setFragmentTexture:res.planBDepthTex atIndex:0];
            [enc setFragmentTexture:res.worldDepth atIndex:1];
            const float keepNativeDepth = 0.0f;
            [enc setFragmentBytes:&keepNativeDepth length:sizeof(float) atIndex:0];
            if (res.nearestSampler) [enc setFragmentSamplerState:res.nearestSampler atIndex:1];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [enc endEncoding];
            recordPassGraphDescriptor(rpd, @"MRTX_PlanBDepthMerge", nil, true, 1);
            if (outDepthSynced) *outDepthSynced = YES;
        }
    }

    return YES;
}

static void collectUniversalPassAttachments(MRTXCompiledPass *gp,
                                            MRTXCompiledPack *pack,
                                            id<MTLTexture> __strong *outTex,
                                            NSInteger *outAttSlots,
                                            NSInteger *outCtxSlots,
                                            int *outCount,
                                            uint32_t *outWrittenMask) {
    *outCount = 0;
    if (outWrittenMask) *outWrittenMask = 0;
    if (!gp || !pack || gp.isVoidFragment) return;
    NSArray<NSNumber *> *slots = gp.mrtColorSlots ?: @[@0];
    int count = 0;
    for (NSUInteger i = 0; i < slots.count && count < 8; ++i) {
        NSInteger attSlot = [slots[i] integerValue];
        if (attSlot < 0 || attSlot >= 8) continue;
        NSInteger ctxIdx = attSlot;
        if (i < gp.outputTargets.count) {
            NSInteger parsed = parseColortexSlotRuntime(gp.outputTargets[i]);
            if (parsed >= 0 && parsed < 16) ctxIdx = parsed;
        }
        id<MTLTexture> tex = getPoolSlotTex(pack.colortexPingA, ctxIdx);
        if (!tex) continue;
        outTex[count] = tex;
        outAttSlots[count] = attSlot;
        outCtxSlots[count] = ctxIdx;
        if (outWrittenMask) *outWrittenMask |= (1u << (uint32_t)ctxIdx);
        count++;
    }
    *outCount = count;
}

static BOOL sameUniversalAttachmentLayout(MRTXCompiledPass *a,
                                          MRTXCompiledPass *b,
                                          MRTXCompiledPack *pack) {
    if (!a || !b) return NO;
    if (a == b) return YES;
    if (a.isVoidFragment != b.isVoidFragment) return NO;
    id<MTLTexture> texA[8] = {}, texB[8] = {};
    NSInteger attA[8] = {}, attB[8] = {};
    NSInteger ctxA[8] = {}, ctxB[8] = {};
    int cntA = 0, cntB = 0;
    collectUniversalPassAttachments(a, pack, texA, attA, ctxA, &cntA, nullptr);
    collectUniversalPassAttachments(b, pack, texB, attB, ctxB, &cntB, nullptr);
    if (cntA != cntB) return NO;
    for (int i = 0; i < cntA; ++i) {
        if (attA[i] != attB[i] || ctxA[i] != ctxB[i] || texA[i] != texB[i]) return NO;
    }
    return YES;
}

BOOL encodeUniversalGBufferReplay(id<MTLCommandBuffer> cmdBuf,
                                  MRTXCompiledPack *pack,
                                  const metalrtx::MRTXFrameUniforms &fu,
                                  const metalrtx::MRTXExtendedUniforms &eu,
                                  const metalrtx::MRTXShadowUniforms &shu,
                                  const std::vector<PlanBRecordedDraw> &draws,
                                  id<MTLTexture> __strong *activeColortex,
                                  bool *pingFlip,
                                  const std::function<BOOL(planb::Stage)> &encodeStage,
                                  uint32_t &dirtyMips, bool probeFrame, int debugMode,
                                  uint32_t *outWrittenMask,
                                  uint32_t *outTerrainCount,
                                  uint32_t *outWaterCount,
                                  BOOL *outDepthSynced) {
    if (outWrittenMask) *outWrittenMask = 0;
    if (outTerrainCount) *outTerrainCount = 0;
    if (outWaterCount) *outWaterCount = 0;
    if (outDepthSynced) *outDepthSynced = NO;
    MRTXRenderResources *res = g_res;
    if (!cmdBuf || !res || !pack || !res.planBDepthTex || !res.planBDepthWriteState ||
        !res.worldDepth || !pack.gbuffersTerrainPass || !pack.gbuffersTerrainPass.pipelineState) {
        return NO;
    }

    MRTXCompiledPass *terrainPass = pack.gbuffersTerrainPass;
    auto programForKind = [&](unsigned kind) -> MRTXCompiledPass * {
        switch (planb::drawProgram(kind, terrainPass.pipelineState != nil,
                                  pack.gbuffersTerrainCutoutPass.pipelineState != nil,
                                  pack.gbuffersWaterPass.pipelineState != nil)) {
            case planb::DrawProgram::Cutout: return pack.gbuffersTerrainCutoutPass;
            case planb::DrawProgram::Water: return pack.gbuffersWaterPass;
            case planb::DrawProgram::Terrain: return terrainPass;
            default: return nil;
        }
    };
    MRTXCompiledPass *cutoutPass = programForKind(1);
    MRTXCompiledPass *waterPass = programForKind(2);
    MRTXCompiledPass *actorPass = pack.gbuffersEntitiesPass;
    MRTXCompiledPass *sky = pack.gbuffersSkyBasicPass;
    // A procedural skybasic consumes gl_FragCoord, the view and live
    // celestial uniforms. The native cloud mask, dome and disc are not
    // scene color inputs. Sky fills only uncovered far-depth pixels.
    const bool skyEnabled = !debugMode && sky.pipelineState && !sky.trianglePull &&
        !sky.isVoidFragment && !sky.readsDepth0 && !sky.readMask &&
        res.planBDepthReadOnlyState && sameUniversalAttachmentLayout(sky, terrainPass, pack);
    id<MTLTexture> actorLightmap = nil;
    uint32_t actorCount = 0;

    constexpr NSUInteger kRenderChunkGlobalBytes = 0x3e0;
    uint32_t opCount = 0, atCount = 0, trCount = 0;
    uint32_t casterCount = 0;
    std::vector<uint8_t> casts(draws.size(), 0);
    for (const PlanBRecordedDraw &d : draws) {
        if (!d.vb0 || !d.vb1 || !d.indexBuffer || !d.tex1 || d.indexCount == 0) continue;
        if (d.route == planb::Route::Actor) {
            if (!actorPass.actorStream || !actorPass.pipelineState) continue;
            uint32_t info[4];
            if (!triangleRange(d, info)) return NO;
            ++actorCount;
            continue;
        }
        if (!actorLightmap && d.tex0) actorLightmap = d.tex0;
        // The legacy ftransform path reads the Metal MVP directly. Validate the
        // complete RenderChunk block before issuing any reversed-Z replay work.
        if (fu.isReversedZ > 0.5f &&
            (d.vb0.storageMode == MTLStorageModePrivate || d.vb0Offset > d.vb0.length ||
             d.vb0.length - d.vb0Offset < kRenderChunkGlobalBytes || !d.vb0.contents)) return NO;
        MRTXCompiledPass *gp = d.route == planb::Route::Water ? waterPass : (d.route == planb::Route::Cutout ? cutoutPass : terrainPass);
        uint32_t info[4];
        if (gp.trianglePull && !triangleRange(d, info)) {
            MRTXFullReportError(@"planb", @"RenderChunk triangle stream out of bounds or unsupported topology");
            return NO;
        }
        float eye[3];
        if (!pack.shadowsDisabled && planb::isShadowCaster(d.route) && planBSectionEye(d, eye)) {
            float center[3] = {8.f-eye[0], 8.f-eye[1], 8.f-eye[2]};
            if (planb::visibleCaster(d.route, !pack.skipCutoutCasters, center, shu)) {
                casts[&d - draws.data()] = 1;
                ++casterCount;
            }
        }
        if (d.route == planb::Route::Water) ++trCount;
        else if (d.route == planb::Route::Cutout) ++atCount;
        else ++opCount;
    }
    if (outTerrainCount) *outTerrainCount = opCount + atCount;
    if (outWaterCount) *outWaterCount = trCount;

    id<MTLTexture> tDummy[8] = {};
    NSInteger aDummy[8] = {}, cDummy[8] = {};
    int cntDummy = 0;
    uint32_t maskTerrain = 0, maskCutout = 0, maskWater = 0;
    collectUniversalPassAttachments(terrainPass, pack, tDummy, aDummy, cDummy, &cntDummy, &maskTerrain);
    collectUniversalPassAttachments(cutoutPass, pack, tDummy, aDummy, cDummy, &cntDummy, &maskCutout);
    collectUniversalPassAttachments(waterPass, pack, tDummy, aDummy, cDummy, &cntDummy, &maskWater);
    uint32_t maskActor = 0;
    if (actorCount)
        collectUniversalPassAttachments(actorPass, pack, tDummy, aDummy, cDummy, &cntDummy, &maskActor);
    const uint32_t terrainWrittenMask = maskTerrain | (atCount ? maskCutout : 0) | maskActor;
    if (outWrittenMask) *outWrittenMask = terrainWrittenMask | (trCount ? maskWater : 0);
    const uint32_t mipMask = pack.mipmappedColortexMask | pack.colortexMipmapsMask;


    uint32_t beforeTerrain = pack.shadowPass.readMask | terrainPass.readMask, clearBoth = 0;
    uint32_t beforeWater = beforeTerrain | cutoutPass.readMask | (actorCount ? actorPass.readMask : 0);
    uint32_t needInitial = terrainWrittenMask | (trCount ? maskWater : 0) | beforeWater;
    uint32_t overwritten = 0, deferredWrites = 0;
    for (MRTXCompiledPass *cp in pack.passes) {
        if ([cp.stage isEqualToString:@"begin"] || [cp.stage isEqualToString:@"prepare"])
            beforeTerrain |= cp.readMask | cp.writeMask | cp.flipBuffersMask;
        if ([cp.stage isEqualToString:@"gbuffers"] || [cp.stage isEqualToString:@"shadow"]) continue;
        const uint32_t uses = cp.readMask | cp.blendedMask | cp.flipBuffersMask;
        if ([cp.stage isEqualToString:@"deferred"]) {
            beforeWater |= uses | cp.writeMask;
            deferredWrites |= planb::flipsAfterPass(cp.writeMask, cp.flipBuffersMask, cp.noFlipMask) &
                              cp.writeMask & ~cp.blendedMask;
        }
        needInitial |= uses & ~overwritten;
        clearBoth |= cp.blendedMask | (cp.flipBuffersMask & ~cp.writeMask);
        overwritten |= planb::flipsAfterPass(cp.writeMask, cp.flipBuffersMask, cp.noFlipMask) &
                       cp.writeMask & ~cp.blendedMask;
    }
    // Clear only inputs whose first access needs defined contents. Batch
    // remaining pre-reads in a bounded MRT encoder, including cold history.
    SEL encSel = @selector(renderCommandEncoderWithDescriptor:);
    IMP origEncImp = getOrigImp(cmdBuf, encSel);
    if (!origEncImp) return NO;
    MTLRenderPassDescriptor *clears = nil;
    NSUInteger clearCount = 0;
    auto flushClears = [&]() -> bool {
        if (!clearCount) return true;
        id<MTLRenderCommandEncoder> enc =
            reinterpret_cast<id<MTLRenderCommandEncoder> (*)(id, SEL, MTLRenderPassDescriptor *)>(origEncImp)(cmdBuf, encSel, clears);
        if (!enc) return false;
        enc.label = @"MRTX_InitialInputs";
        [enc endEncoding];
        recordPassGraphDescriptor(clears, enc.label, nil, true, 0);
        clears = nil;
        clearCount = 0;
        return true;
    };
    auto queueClear = [&](id<MTLTexture> target, MTLClearColor color) -> bool {
        id<MTLTexture> first = clears.colorAttachments[0].texture;
        if (clearCount && (clearCount == 8 || target.width != first.width || target.height != first.height) &&
            !flushClears()) return false;
        if (!clears) clears = [MTLRenderPassDescriptor renderPassDescriptor];
        auto att = clears.colorAttachments[clearCount++];
        att.texture = target;
        att.loadAction = MTLLoadActionClear;
        att.clearColor = color;
        att.storeAction = MTLStoreActionStore;
        return true;
    };
    if (trCount) {
        beforeWater |= waterPass.readMask;
        needInitial |= waterPass.readMask & ~deferredWrites;
    }
    beforeWater |= beforeTerrain;
    needInitial |= beforeTerrain | clearBoth;
    uint32_t clearOnWater = 0;
    MTLClearColor firstColor[16] = {};
    uint32_t clearOnTerrain = 0;
    for (int i = 0; i < 16; ++i) {
        const uint32_t bit = (1u << (uint32_t)i);
        if ((pack.referencedColortexMask & bit) == 0) continue;
        id<MTLTexture> ctA = getPoolSlotTex(pack.colortexPingA, i);
        id<MTLTexture> ctB = getPoolSlotTex(pack.colortexPingB, i);
        if (!ctA) continue;
        const BOOL isPersistent = (pack.persistentColortexMask & bit) != 0;
        const BOOL prevValid = (pack.persistentClearedMask & bit) != 0;
        if (isPersistent && prevValid) {
            pingFlip[i] = ctB && planb::startOnB(bit, pack.persistentColortexMask,
                                                  pack.persistentClearedMask, pack.persistentPingFlipMask);
            activeColortex[i] = pingFlip[i] ? ctB : ctA;
            dirtyMips |= bit;
            continue;
        }
        if (!isPersistent && !(needInitial & bit)) continue;
        MTLClearColor cc = [pack colortexClearColorAtSlot:i];
        // Iris defaults apply only when the pack omitted colortexNClearColor.
        // Explicit black remains distinct from an absent directive.
        if ((pack.explicitClearColorMask & bit) == 0) {
            if (i == 0) cc = MTLClearColorMake(eu.fogColor[0], eu.fogColor[1], eu.fogColor[2], 1.0);
            if (i == 1) cc = MTLClearColorMake(1.0, 1.0, 1.0, 1.0);
        }
        firstColor[i] = cc;
        if ((maskTerrain & bit) && !(beforeTerrain & bit)) {
            clearOnTerrain |= bit;
        } else if (trCount && (maskWater & bit) && !((beforeWater | terrainWrittenMask) & bit)) {
            clearOnWater |= bit;
        } else if (!queueClear(ctA, cc)) return NO;
        if (ctB && (isPersistent || (clearBoth & bit)) && !queueClear(ctB, cc)) return NO;
        dirtyMips |= bit;
        if (isPersistent) {
            pack.persistentClearedMask |= bit;
            pack.persistentPingFlipMask = static_cast<uint16_t>(pack.persistentPingFlipMask & ~(1u << (uint32_t)i));
        }
        activeColortex[i] = ctA;
        pingFlip[i] = false;
    }
    if (!flushClears()) return NO;

    PlanBDrawHookGuard guard;

    auto isOutputTexture = [](id<MTLTexture> cand, id<MTLTexture> __strong const *outs, int outCount) -> bool {
        if (!cand) return false;
        const void *ptr = (__bridge const void *)cand;
        for (int i = 0; i < outCount; ++i) {
            if (outs[i] && (__bridge const void *)outs[i] == ptr) return true;
        }
        return false;
    };

    auto buildGeomRPD = [&](MRTXCompiledPass *gp, BOOL clearDepth,
                            id<MTLTexture> __strong *outTex, int *outCount) -> MTLRenderPassDescriptor * {
        NSInteger attSlots[8] = {}, ctxSlots[8] = {};
        int count = 0;
        collectUniversalPassAttachments(gp, pack, outTex, attSlots, ctxSlots, &count, nullptr);
        *outCount = count;
        MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
        if (gp.isVoidFragment || count == 0) {
            rpd.renderTargetWidth = res.planBDepthTex.width;
            rpd.renderTargetHeight = res.planBDepthTex.height;
        } else {
            for (int i = 0; i < count; ++i) {
                NSInteger sl = attSlots[i];
                const int ci = (int)ctxSlots[i];
                const bool clear = ((clearDepth ? clearOnTerrain :
                    (gp == waterPass ? clearOnWater : 0u)) & planb::slotBit(ci)) != 0;
                outTex[i] = activeColortex[ci];
                rpd.colorAttachments[sl].texture = outTex[i];
                rpd.colorAttachments[sl].loadAction = clear ? MTLLoadActionClear : MTLLoadActionLoad;
                if (clear) rpd.colorAttachments[sl].clearColor = firstColor[ci];
                rpd.colorAttachments[sl].storeAction = MTLStoreActionStore;
            }
        }
        rpd.depthAttachment.texture = res.planBDepthTex;
        rpd.depthAttachment.loadAction = clearDepth ? MTLLoadActionClear : MTLLoadActionLoad;
        if (clearDepth) rpd.depthAttachment.clearDepth = 1.0;
        rpd.depthAttachment.storeAction = MTLStoreActionStore;
        return rpd;
    };

    auto screenEu = eu;
    planBPostProjection(screenEu.gbufferProjection, screenEu.gbufferProjectionInverse,
                        screenEu.gbufferPreviousProjection);
    auto screenFu = fu;
    std::memcpy(screenFu.viewProj, screenEu.gbufferProjection, sizeof(screenFu.viewProj));
    std::memcpy(screenFu.invViewProj, screenEu.gbufferProjectionInverse, sizeof(screenFu.invViewProj));
    screenFu.isReversedZ = 0.f;
    bool inputConflict = false;
    auto bindPassCommon = [&](id<MTLRenderCommandEncoder> enc, MRTXCompiledPass *gp,
                              id<MTLTexture> __strong const *outTex, int outCount,
                              id<MTLTexture> __strong const *readOverrides) {
        [enc setRenderPipelineState:gp.pipelineState];
        id<MTLDepthStencilState> dss = (gp == pack.shadowPass || gp.depthWriteEnabled || !res.planBDepthReadOnlyState)
            ? res.planBDepthWriteState : res.planBDepthReadOnlyState;
        if (dss) [enc setDepthStencilState:dss];
        [enc setVertexBytes:&fu length:sizeof(fu) atIndex:2];
        [enc setVertexBytes:&eu length:sizeof(eu) atIndex:3];
        [enc setVertexBytes:&shu length:sizeof(shu) atIndex:4];
        // Water SSR, actors and sky use the same Metal gl_FragCoord convention
        // as post. Shadow rasterization already flips clip Y in its vertex stage.
        const bool shadow = gp == pack.shadowPass;
        [enc setFragmentBytes:(shadow ? &fu : &screenFu) length:sizeof(fu) atIndex:0];
        [enc setFragmentBytes:(shadow ? &eu : &screenEu) length:sizeof(eu) atIndex:1];
        [enc setFragmentBytes:&shu length:sizeof(shu) atIndex:2];
        id<MTLSamplerState> linear = (gp.readMask & mipMask) ? res.packMipLinear : res.linearSampler;
        if (linear) {
            [enc setFragmentSamplerState:linear atIndex:0];
            if (gp.vertexInputSlots.count > 0) [enc setVertexSamplerState:linear atIndex:0];
        }
        id<MTLSamplerState> atlas = res.packMipNearest ?: res.nearestSampler;
        if (atlas) {
            [enc setFragmentSamplerState:atlas atIndex:2];
            if (gp.vertexInputSlots.count > 0) [enc setVertexSamplerState:atlas atIndex:2];
        }
        if (res.nearestSampler) {
            [enc setFragmentSamplerState:res.nearestSampler atIndex:1];
            if (gp.vertexInputSlots.count > 0) [enc setVertexSamplerState:res.nearestSampler atIndex:1];
        }
        // The compiler removes unused inputs. Resolve each fragment texture
        // by name, including packs with no lightmap or no atlas at all.
        for (NSUInteger ti = 0; ti < gp.inputNames.count; ++ti) {
            NSString *inName = gp.inputNames[ti];
            if (!inName.length) continue;
            NSString *low = inName.lowercaseString;
            id<MTLTexture> tex = nil;
            NSInteger ctxSlot = parseColortexSlotRuntime(inName);
            if ([low isEqualToString:@"lightmap"] || [low isEqualToString:@"gtexture"]) {
                if (gp == sky) [enc setFragmentTexture:res.shadowWhiteTex atIndex:ti];
                continue;
            }
            if ([low isEqualToString:@"normals"]) tex = res.neutralNormalTex;
            else if ([low isEqualToString:@"specular"]) tex = res.neutralSpecularTex;
            else if (readOverrides && ctxSlot >= 0 && ctxSlot < 16 && readOverrides[ctxSlot]) tex = readOverrides[ctxSlot];
            else if (planb::depthSource(low.UTF8String ?: "", planb::Stage::Composite) == planb::DepthSource::Synced)
                tex = res.planBSyncedDepthTex;
            else if (gp == waterPass && planb::depthSource(low.UTF8String ?: "", planb::Stage::Composite) == planb::DepthSource::Opaque)
                tex = res.opaqueDepthTex;
            else if (gp != waterPass && [low hasPrefix:@"depthtex"]) tex = res.depthWhiteTex;
            else tex = resolvePackInputTexture(inName, res, pack, activeColortex, nil, NO, NO, YES, YES);
            if (isOutputTexture(tex, outTex, outCount)) {
                inputConflict = true;
                MRTXFullReportError(@"geometry", [NSString stringWithFormat:@"%@ fragment input %@ missing its snapshot", gp.name, inName]);
                return;
            }
            if (!tex) {
                notePlanBSubstitution(pack, inName, @"Missing fragment texture, using neutral input");
                if ([low hasPrefix:@"depthtex"] || [low hasPrefix:@"dhdepthtex"]) tex = res.depthWhiteTex ?: res.shadowWhiteTex;
                else if ([low isEqualToString:@"noisetex"] || [low isEqualToString:@"noise"]) tex = res.noise256Tex ?: res.shadowWhiteTex;
                else tex = res.shadowWhiteTex;
            }
            if (tex) [enc setFragmentTexture:tex atIndex:ti];
        }
        for (NSUInteger vi = 0; vi < gp.vertexInputSlots.count; ++vi) {
            NSString *vName = gp.vertexInputSlots[vi];
            if (!vName.length) continue;
            NSString *low = vName.lowercaseString;
            id<MTLTexture> vTex = nil;
            NSInteger vCtxSlot = parseColortexSlotRuntime(vName);
            if ([low isEqualToString:@"normals"]) vTex = res.neutralNormalTex;
            else if ([low isEqualToString:@"specular"]) vTex = res.neutralSpecularTex;
            else if ([low isEqualToString:@"lightmap"] || [low isEqualToString:@"gtexture"]) vTex = res.shadowWhiteTex;
            else if (readOverrides && vCtxSlot >= 0 && vCtxSlot < 16 && readOverrides[vCtxSlot]) vTex = readOverrides[vCtxSlot];
            else if (planb::depthSource(low.UTF8String ?: "", planb::Stage::Composite) == planb::DepthSource::Synced)
                vTex = res.planBSyncedDepthTex;
            else if (gp == waterPass && planb::depthSource(low.UTF8String ?: "", planb::Stage::Composite) == planb::DepthSource::Opaque)
                vTex = res.opaqueDepthTex;
            else if (gp != waterPass && [low hasPrefix:@"depthtex"]) vTex = res.depthWhiteTex;
            else vTex = resolvePackInputTexture(vName, res, pack, activeColortex, nil, NO, NO, YES, YES);
            if (isOutputTexture(vTex, outTex, outCount)) {
                inputConflict = true;
                MRTXFullReportError(@"geometry", [NSString stringWithFormat:@"%@ vertex input %@ missing its snapshot", gp.name, vName]);
                return;
            }
            if (!vTex) {
                notePlanBSubstitution(pack, vName, @"Missing vertex texture, using neutral input");
                vTex = ([low isEqualToString:@"noisetex"] || [low isEqualToString:@"noise"])
                    ? (res.noise256Tex ?: res.shadowWhiteTex)
                    : res.shadowWhiteTex;
            }
            if (vTex) [enc setVertexTexture:vTex atIndex:vi];
        }
    };

    auto replayKind = [&](id<MTLRenderCommandEncoder> enc, MRTXCompiledPass *gp,
                          uint8_t wantKind, id<MTLTexture> __strong const *outTex, int outCount,
                          id<MTLTexture> __strong const *readOverrides) {
        bindPassCommon(enc, gp, outTex, outCount, readOverrides);
        if (inputConflict) return;
        const bool bindVertLM = (gp.vertexInputSlots.count > 0);
        const NSUInteger lmSlot = [gp.inputNames indexOfObject:@"lightmap"];
        const NSUInteger atlasSlot = [gp.inputNames indexOfObject:@"gtexture"];
        MTLCullMode curCull = static_cast<MTLCullMode>(0xFF);
        MTLWinding curWinding = static_cast<MTLWinding>(0xFF);
        id<MTLBuffer> curVB0 = nil;
        NSUInteger curVB0Off = 0;
        id<MTLBuffer> curVB1 = nil;
        NSUInteger curVB1Off = 0;
        id<MTLTexture> curTex0 = nil;
        id<MTLTexture> curTex1 = nil;
        int32_t previousLayer = INT32_MIN;
        const planb::LayerIDs layerIDs{pack.solidMaterial, pack.cutoutMaterial, pack.translucentMaterial};

        for (const PlanBRecordedDraw &d : draws) {
            if (static_cast<uint8_t>(d.route) != wantKind) continue;
            if (!d.vb0 || !d.vb1 || !d.indexBuffer || !d.tex1 || d.indexCount == 0) continue;
            if (gp == pack.shadowPass && !casts[&d - draws.data()]) continue;
            if (d.route == planb::Route::Actor && !gp.actorStream) continue;
            const int32_t layer = planb::layerMaterial(d.route, layerIDs);
            if (previousLayer != layer) {
                const int32_t entity[4] = {layer, 0, 0, 0};
                [enc setVertexBytes:entity length:sizeof(entity) atIndex:8];
                if (gp.materialView) {
                    const int32_t mode = debugMode >= 1 && debugMode <= 4 ? debugMode : 0;
                    const int32_t material[4] = {mode, wantKind == 1 || wantKind == 3, layer, 0};
                    [enc setFragmentBytes:material length:sizeof(material) atIndex:3];
                }
                previousLayer = layer;
            }

            const MTLCullMode effCull = (gp == pack.shadowPass || gp.cullMode == MTLCullModeNone) ? MTLCullModeNone : d.cullMode;
            if (effCull != curCull) {
                [enc setCullMode:effCull];
                curCull = effCull;
            }
            if (d.frontFacingWinding != curWinding) {
                [enc setFrontFacingWinding:d.frontFacingWinding];
                curWinding = d.frontFacingWinding;
            }
            if (gp.actorStream) {
                // The ordinary shadow branch does not dereference the palette.
                [enc setVertexBuffer:d.vb0 offset:d.vb0Offset + (d.poseCount ? kActorPose : 0) atIndex:9];
            }
            if (d.route == planb::Route::Actor) {
                float globals[kRenderChunkGlobalBytes / sizeof(float)] = {};
                const auto *mvp = reinterpret_cast<const float *>(
                    static_cast<const uint8_t *>(d.vb0.contents) + d.vb0Offset + kActorMVP);
                if (!planBActorMatrices(mvp, eu.gbufferProjectionInverse, fu.isReversedZ > 0.5f,
                                        globals + kPlanBVertOffMVP/4, globals + kPlanBVertOffMV/4)) continue;
                std::memcpy(globals + kPlanBVertOffView/4, eu.gbufferModelView, 64);
                // Synthetic actor globals only. MeshContext.xy holds Java light
                // coordinates. The pack handles solar attenuation like terrain.
                globals[8] = std::max(0.f, d.actorLight[0]);
                globals[9] = d.actorLight[1] >= 0.f ? d.actorLight[1] : eu.eyeBrightness[1];
                [enc setVertexBytes:globals length:sizeof(globals) atIndex:0];
            } else if (fu.isReversedZ > 0.5f) {
                // z' = w - z for native ftransform. Explicit GL matrix paths
                // already use the forward projection and never read this MVP.
                float globals[kRenderChunkGlobalBytes / sizeof(float)];
                std::memcpy(globals, static_cast<const uint8_t *>(d.vb0.contents) + d.vb0Offset, sizeof(globals));
                float *mvp = globals + kPlanBVertOffMVP / sizeof(float);
                for (int c = 0; c < 16; c += 4) mvp[c + 2] = mvp[c + 3] - mvp[c + 2];
                [enc setVertexBytes:globals length:sizeof(globals) atIndex:0];
            } else if (d.vb0 != curVB0) {
                [enc setVertexBuffer:d.vb0 offset:d.vb0Offset atIndex:0];
                curVB0 = d.vb0;
                curVB0Off = d.vb0Offset;
            } else if (d.vb0Offset != curVB0Off) {
                [enc setVertexBufferOffset:d.vb0Offset atIndex:0];
                curVB0Off = d.vb0Offset;
            }
            if (d.vb1 != curVB1) {
                [enc setVertexBuffer:d.vb1 offset:d.vb1Offset atIndex:(gp.trianglePull ? 5 : 1)];
                curVB1 = d.vb1;
                curVB1Off = d.vb1Offset;
            } else if (d.vb1Offset != curVB1Off) {
                [enc setVertexBufferOffset:d.vb1Offset atIndex:(gp.trianglePull ? 5 : 1)];
                curVB1Off = d.vb1Offset;
            }
            id<MTLTexture> t0Bind = d.tex0 ?: actorLightmap ?: res.shadowWhiteTex;
            if (t0Bind && t0Bind != curTex0) {
                if (lmSlot != NSNotFound) [enc setFragmentTexture:t0Bind atIndex:lmSlot];
                if (bindVertLM) {
                    for (NSUInteger vi = 0; vi < gp.vertexInputSlots.count; ++vi) {
                        if ([gp.vertexInputSlots[vi].lowercaseString isEqualToString:@"lightmap"]) {
                            [enc setVertexTexture:t0Bind atIndex:vi];
                        }
                    }
                }
                curTex0 = t0Bind;
            }
            if (d.tex1 != curTex1) {
                if (atlasSlot != NSNotFound) [enc setFragmentTexture:d.tex1 atIndex:atlasSlot];
                if (bindVertLM) {
                    for (NSUInteger vi = 0; vi < gp.vertexInputSlots.count; ++vi) {
                        if ([gp.vertexInputSlots[vi].lowercaseString isEqualToString:@"gtexture"]) {
                            [enc setVertexTexture:d.tex1 atIndex:vi];
                        }
                    }
                }
                curTex1 = d.tex1;
            }
            if (gp.trianglePull) {
                uint32_t info[4];
                if (!triangleRange(d, info)) continue; // Validated before encoding.
                [enc setVertexBuffer:d.indexBuffer offset:0 atIndex:6];
                [enc setVertexBytes:info length:sizeof(info) atIndex:7];
                [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:d.indexCount
                      instanceCount:d.instanceCount baseInstance:d.baseInstance];
                continue;
            }
            switch (static_cast<PlanBIndexedDrawKind>(d.drawKind)) {
                case PlanBIndexedDrawKind::kPlain:
                    [enc drawIndexedPrimitives:d.primitiveType
                                    indexCount:d.indexCount
                                     indexType:d.indexType
                                   indexBuffer:d.indexBuffer
                             indexBufferOffset:d.indexBufferOffset];
                    break;
                case PlanBIndexedDrawKind::kInst:
                    [enc drawIndexedPrimitives:d.primitiveType
                                    indexCount:d.indexCount
                                     indexType:d.indexType
                                   indexBuffer:d.indexBuffer
                             indexBufferOffset:d.indexBufferOffset
                                 instanceCount:d.instanceCount];
                    break;
                case PlanBIndexedDrawKind::kInstBase:
                    [enc drawIndexedPrimitives:d.primitiveType
                                    indexCount:d.indexCount
                                     indexType:d.indexType
                                   indexBuffer:d.indexBuffer
                             indexBufferOffset:d.indexBufferOffset
                                 instanceCount:d.instanceCount
                                    baseVertex:d.baseVertex
                                  baseInstance:d.baseInstance];
                    break;
            }
        }
    };

    // Only confirmed world sections cast. Posed first-person and world meshes
    // share a stream signature, so pose alone cannot qualify a caster.
    // shadowtex0 and shadowtex1 refer to the same opaque depth snapshot.
    auto encodeCasters = [&]() -> NSString * {
        MRTXCompiledPass *sp = pack.shadowPass;
        if (!sp.pipelineState) return @"No enabled shadow PSO";
        if (!pack.cameraRelativeShadow) return @"Legacy chunk-local shadow shader, reconvert the pack";
        if (!casterCount) return @"No RenderChunk casters this frame";
        if (!res.depthCopyPSO || !res.nearestSampler) return @"Missing D32 to R32 copy pipeline or point sampler";
        if (sp.trianglePull) {
            for (const auto &d : draws) {
                uint32_t info[4];
                if (casts[&d - draws.data()] && d.indexCount && !triangleRange(d, info))
                    return @"Shadow triangle stream out of bounds";
            }
        }
        const NSUInteger size = pack.shadowResolution;
        auto target = [&](MTLPixelFormat fmt, NSString *name) {
            return makePrivateTexture(res.device, size, size, fmt,
                MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead, name);
        };
        if (!pack.casterDepth) pack.casterDepth = target(MTLPixelFormatDepth32Float, @"MRTX_ShadowD32");
        if (!pack.casterDepthOpaque) pack.casterDepthOpaque = target(MTLPixelFormatR32Float, @"MRTX_ShadowTex01");
        if (!pack.casterDepth || !pack.casterDepthOpaque) return @"Allocation failed for D32 or R32 shadow depth";

        const NSUInteger n = sp.isVoidFragment ? 0 : sp.mrtColorSlots.count;
        if (n > 2 || (!n && !sp.isVoidFragment)) return @"Unsupported shadow color attachment count";
        id<MTLTexture> colors[2] = {};
        for (NSUInteger i = 0; i < n; ++i) {
            NSString *name = i < sp.outputTargets.count ? sp.outputTargets[i] : nil;
            if ([name isEqualToString:@"shadowcolor0"]) {
                if (!pack.casterColor0) pack.casterColor0 = target(MTLPixelFormatRGBA16Float, @"MRTX_ShadowColor0");
                colors[i] = pack.casterColor0;
            } else if ([name isEqualToString:@"shadowcolor1"]) {
                if (!pack.casterColor1) pack.casterColor1 = target(MTLPixelFormatRGBA16Float, @"MRTX_ShadowColor1");
                colors[i] = pack.casterColor1;
            } else return @"Unsupported shadow color target";
            if (!colors[i]) return @"Allocation failed for shadow color";
            if (sp.mrtColorSlots[i].unsignedIntegerValue >= 8 || (i && colors[i] == colors[0]))
                return @"Invalid or duplicate shadow color attachment";
        }
        MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
        const MTLLoadAction load = MTLLoadActionClear;
        rpd.depthAttachment.texture = pack.casterDepth;
        rpd.depthAttachment.loadAction = load;
        rpd.depthAttachment.storeAction = MTLStoreActionStore;
        rpd.depthAttachment.clearDepth = 1.0;
        for (NSUInteger i = 0; i < n; ++i) {
            auto att = rpd.colorAttachments[sp.mrtColorSlots[i].unsignedIntegerValue];
            att.texture = colors[i];
            att.loadAction = load;
            att.storeAction = MTLStoreActionStore;
            att.clearColor = MTLClearColorMake(1, 1, 1, 1);
        }
        id<MTLRenderCommandEncoder> enc =
            reinterpret_cast<id<MTLRenderCommandEncoder> (*)(id, SEL, MTLRenderPassDescriptor *)>(origEncImp)(cmdBuf, encSel, rpd);
        if (!enc) return @"Shadow encoder unavailable";
        NSString *label = @"MRTX_ShadowOpaque";
        enc.label = label;
        // Forward depth. Bound slope bias to two shadow texels.
        // Limit the offset to a single map texel in projected depth.
        [enc setDepthBias:1.f slopeScale:1.5f clamp:1.f / float(size)];
        if (opCount) replayKind(enc, sp, 0, colors, int(n), nullptr);
        if (atCount && !pack.skipCutoutCasters) replayKind(enc, sp, 1, colors, int(n), nullptr);
        [enc endEncoding];
        if (inputConflict) return @"Shadow input conflict";
        recordPassGraphDescriptor(rpd, label, nil, true, casterCount);
        metalrtx::PostProcessUniforms dummy{};
        if (!encodeFullscreenPass(cmdBuf, pack.casterDepthOpaque, res.depthCopyPSO, pack.casterDepth, nil, nil,
                                    res.linearSampler, res.nearestSampler, dummy, pack.casterDepthOpaque.label)) return @"Shadow depth-copy encoder unavailable";
        return nil;
    };
    if (terrainPass.readsDepth0 || pack.shadowPass.readsDepth0) {
        // A depth2d parameter must never receive the R32 color fallback.
        if (!res.planBSyncedDepthTex) return NO;
        MTLRenderPassDescriptor *farPass = [MTLRenderPassDescriptor renderPassDescriptor];
        farPass.depthAttachment.texture = res.planBSyncedDepthTex;
        farPass.depthAttachment.loadAction = MTLLoadActionClear;
        farPass.depthAttachment.clearDepth = 1.0;
        farPass.depthAttachment.storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> enc =
            reinterpret_cast<id<MTLRenderCommandEncoder> (*)(id, SEL, MTLRenderPassDescriptor *)>(origEncImp)(cmdBuf, encSel, farPass);
        if (!enc) return NO;
        enc.label = @"MRTX_InitialDepth";
        [enc endEncoding];
    }
    if (pack.shadowsDisabled) pack.casterMapsReady = NO;
    else if (pack.usesShadowDepth || pack.usesShadowColor) {
        NSString *failure = encodeCasters();
        pack.casterMapsReady = planb::useCasterMaps(pack.cameraRelativeShadow, casterCount, !failure);
        if (failure) notePlanBSubstitution(pack, @"shadow", [failure stringByAppendingString:@", using full-size white maps"]);
    }

    if (beforeTerrain && !encodeStage(planb::Stage::BeforeTerrain)) return NO;
    // Geometry partially updates its attachments. Preserve the pre-pass
    // image for vertex and fragment reads without losing uncovered pixels.
    auto prepareReads = [&](uint32_t reads, uint32_t writes, bool copyDepth,
                            id<MTLTexture> __strong *overrides) -> bool {
        const uint32_t overlap = planb::snapshotMask(reads, writes);
        generateReadMips(cmdBuf, activeColortex, dirtyMips, mipMask & reads & ~overlap);
        if (!overlap && !copyDepth) return true;
        id<MTLBlitCommandEncoder> blit = [cmdBuf blitCommandEncoder];
        if (!blit) return false;
        blit.label = @"MRTX_GeometryInputs";
        auto copy = [&](id<MTLTexture> source, id<MTLTexture> dest) -> bool {
            if (!source || !dest || source == dest || source.width != dest.width ||
                source.height != dest.height || source.pixelFormat != dest.pixelFormat) return false;
            [blit copyFromTexture:source sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
                      sourceSize:MTLSizeMake(source.width, source.height, 1)
                       toTexture:dest destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0,0,0)];
            return true;
        };
        bool ok = !copyDepth || copy(res.planBDepthTex, res.planBSyncedDepthTex);
        for (int ci = 0; ok && ci < 16; ++ci) {
            if (!(overlap & planb::slotBit(ci))) continue;
            id<MTLTexture> other = getPoolSlotTex(planb::snapshotOnB(pingFlip[ci])
                ? pack.colortexPingB : pack.colortexPingA, ci);
            ok = copy(activeColortex[ci], other);
            if (ok && (mipMask & planb::slotBit(ci)) && other.mipmapLevelCount > 1)
                [blit generateMipmapsForTexture:other];
            overrides[ci] = other;
        }
        [blit endEncoding];
        return ok;
    };

    // Only merge encoders if the next program needs no image produced
    // by earlier draws in the same render pass.
    const bool mergeCutout = atCount && !cutoutPass.readsDepth0 &&
        !(cutoutPass.readMask & maskTerrain) && sameUniversalAttachmentLayout(terrainPass, cutoutPass, pack);
    const bool mergeActors = actorCount && (!atCount || mergeCutout) && !actorPass.readsDepth0 &&
        !(actorPass.readMask & maskTerrain) && sameUniversalAttachmentLayout(terrainPass, actorPass, pack);
    const uint32_t firstReads = terrainPass.readMask | (mergeCutout ? cutoutPass.readMask : 0) |
                                (mergeActors ? actorPass.readMask : 0);
    {
        id<MTLTexture> pre[16] = {}, outTex[8] = {};
        int outCount = 0;
        if (!prepareReads(firstReads, maskTerrain, false, pre)) return NO;
        MTLRenderPassDescriptor *rpd = buildGeomRPD(terrainPass, YES, outTex, &outCount);
        id<MTLRenderCommandEncoder> enc =
            reinterpret_cast<id<MTLRenderCommandEncoder> (*)(id, SEL, MTLRenderPassDescriptor *)>(origEncImp)(cmdBuf, encSel, rpd);
        if (!enc) return NO;
        enc.label = @"MRTX_UnivGBufferTerrainPass";
        if (opCount) replayKind(enc, terrainPass, 0, outTex, outCount, pre);
        if (mergeCutout) replayKind(enc, cutoutPass, 1, outTex, outCount, pre);
        if (mergeActors) replayKind(enc, actorPass, 3, outTex, outCount, pre);
        if (skyEnabled) {
            bindPassCommon(enc, sky, outTex, outCount, nullptr);
            if (inputConflict) { [enc endEncoding]; return NO; }
            [enc setDepthStencilState:res.planBDepthReadOnlyState];
            [enc setCullMode:MTLCullModeNone];
            // Half4 positions (-1,-1,1), (3,-1,1), (-1,3,1) plus
            // neutral attributes in the converter's 20-byte stage-in.
            const uint16_t corners[3][10] = {
                {0xbc00,0xbc00,0x3c00,0x3c00,0xffff,0xffff,0,0,0,15},
                {0x4200,0xbc00,0x3c00,0x3c00,0xffff,0xffff,0,0,0,15},
                {0xbc00,0x4200,0x3c00,0x3c00,0xffff,0xffff,0,0,0,15}
            };
            float globals[kRenderChunkGlobalBytes/sizeof(float)] = {};
            std::memcpy(globals + kPlanBVertOffView/4, eu.gbufferModelView, 64);
            setIdentity4x4(globals + kPlanBVertOffMV/4);
            setIdentity4x4(globals + kPlanBVertOffMVP/4);
            [enc setVertexBytes:globals length:sizeof(globals) atIndex:0];
            [enc setVertexBytes:corners length:sizeof(corners) atIndex:1];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        }
        [enc endEncoding];
        if (inputConflict) return NO;
        recordPassGraphDescriptor(rpd, enc.label, nil, true,
            opCount + (mergeCutout ? atCount : 0u) + (mergeActors ? actorCount : 0u) + unsigned(skyEnabled));
        dirtyMips |= maskTerrain;
    }
    auto geometryPass = [&](MRTXCompiledPass *gp, uint8_t kind, uint32_t writes,
                            uint32_t count, NSString *label) -> bool {
        id<MTLTexture> pre[16] = {}, outTex[8] = {};
        if (!gp.pipelineState || !prepareReads(gp.readMask, writes, gp.readsDepth0, pre)) return false;
        int outCount = 0;
        MTLRenderPassDescriptor *rpd = buildGeomRPD(gp, NO, outTex, &outCount);
        id<MTLRenderCommandEncoder> enc =
            reinterpret_cast<id<MTLRenderCommandEncoder> (*)(id, SEL, MTLRenderPassDescriptor *)>(origEncImp)(cmdBuf, encSel, rpd);
        if (!enc) return false;
        enc.label = label;
        replayKind(enc, gp, kind, outTex, outCount, pre);
        [enc endEncoding];
        if (inputConflict) return false;
        recordPassGraphDescriptor(rpd, label, nil, true, count);
        dirtyMips |= writes;
        return true;
    };
    if (atCount && !mergeCutout && !geometryPass(cutoutPass, 1, maskCutout, atCount, @"MRTX_Cutout")) return NO;
    if (actorCount && !mergeActors && !geometryPass(actorPass, 3, maskActor, actorCount, @"MRTX_Entities")) return NO;

    // Step C: Copy pre-water opaque D32F depth into opaqueDepthTex (depthtex1, R32Float).
    const bool waterNeedsOpaque = trCount && ([waterPass.inputNames containsObject:@"depthtex1"] ||
        [waterPass.inputNames containsObject:@"depthtex2"] || [waterPass.vertexInputSlots containsObject:@"depthtex1"] ||
        [waterPass.vertexInputSlots containsObject:@"depthtex2"]);
    if (pack.usesOpaqueDepth || waterNeedsOpaque || probeFrame) {
        if (!res.opaqueDepthTex || !res.depthCopyPSO) return NO;
        metalrtx::PostProcessUniforms dummy{};
        if (!encodeFullscreenPass(cmdBuf, res.opaqueDepthTex, res.depthCopyPSO,
                             res.planBDepthTex, nil, nil,
                             res.linearSampler, res.nearestSampler, dummy, @"MRTX_PlanBOpaqueDepthCopy")) return NO;
    }

    if (!encodeStage(planb::Stage::Deferred)) return NO;

    if (trCount && !geometryPass(waterPass, 2, maskWater, trCount, @"MRTX_UnivGBufferWaterPass")) return NO;

    // The forward-Z attachment is now the exact post-water depthtex0.
    // A min with native depth reintroduces rejected alpha and unjittered surfaces.
    if (outDepthSynced) *outDepthSynced = YES;
    return YES;
}

bool planBMaybeHookIndexedDraw(id enc, SEL _cmd, MTLPrimitiveType t, NSUInteger count, MTLIndexType it,
                               id<MTLBuffer> ib, NSUInteger off,
                               PlanBIndexedDrawKind kind,
                               NSUInteger instanceCount, NSInteger baseVertex, NSUInteger baseInstance,
                               IMP orig) {
    const int mode = planBModeAtomic().load(std::memory_order_relaxed);
    const bool planBActive = (mode >= 1 && mode <= 3);
    const uint32_t curFrameId = planBPresentFrameCounter().load(std::memory_order_relaxed);
    const bool needCamCapture = (planBCamLastCapturedFrame().load(std::memory_order_relaxed) != curFrameId);
    const bool wantRecord = (!planBActive &&
                             planBHasActivePack().load(std::memory_order_relaxed) &&
                             planBInWorld().load(std::memory_order_relaxed) &&
                             !planBDetectedVVAtomic().load(std::memory_order_relaxed));
    if (!planBActive && !needCamCapture && !wantRecord) return false;
    PlanBRuntimeState &st = planBState();
    auto skipDraw = [&](std::atomic<uint32_t> &counter) {
        if (planBActive) {
            counter.fetch_add(1, std::memory_order_relaxed);
            planBSkippedDraws().fetch_add(1, std::memory_order_relaxed);
        }
        return false;
    };
    PlanBEncoderState snap;
    {
        std::lock_guard<std::recursive_mutex> lock(st.mutex);
        auto mit = planBEncoders().find(reinterpret_cast<uintptr_t>((__bridge void *)enc));
        if (mit == planBEncoders().end()) return skipDraw(st.skip.encMiss);
        snap = mit->second;
    }
    id<MTLRenderPipelineState> origPSO = snap.pso;
    if (!origPSO) return skipDraw(st.skip.psoNil);
    PlanBPSODescCache cachedDesc{};
    bool descFound = false;
    bool descIsRenderChunk4Attr = false;
    {
        std::lock_guard<std::recursive_mutex> lock(st.mutex);
        auto dit = st.descs.find(reinterpret_cast<uintptr_t>((__bridge const void *)origPSO));
        if (dit != st.descs.end()) {
            cachedDesc = dit->second;
            descFound = true;
            descIsRenderChunk4Attr = dit->second.isRenderChunk4Attr;
        }
    }
    if (!descFound) return skipDraw(st.skip.descMiss);
    const bool singleTarget = cachedDesc.colorAttachmentCount == 1 && cachedDesc.hasDepth;
    if ((!snap.world && !planBActive) || !singleTarget) return false;
    planb::Draw draw{};
    draw.stream = cachedDesc.stream;
    draw.pipeline = cachedDesc.pipelineHash;
    draw.count = count;
    draw.triangle = t == MTLPrimitiveTypeTriangle;
    draw.blend = cachedDesc.blendingEnabled[0];
    draw.src = static_cast<unsigned>(cachedDesc.srcRGBBlend[0]);
    draw.dst = static_cast<unsigned>(cachedDesc.dstRGBBlend[0]);
    draw.compare = snap.compare;
    draw.writesDepth = snap.depthWrite;
    draw.textureMask = snap.textureMask;
    draw.tex[0] = {uint32_t(snap.fragTex0W), uint32_t(snap.fragTex0H)};
    draw.tex[1] = {uint32_t(snap.fragTex1W), uint32_t(snap.fragTex1H)};
    draw.tex[2] = {uint32_t(snap.fragTex2.width), uint32_t(snap.fragTex2.height)};
    using planb::Route;
    Route route;
    {
        std::lock_guard<std::recursive_mutex> lock(st.mutex);
        route = planb::classify(draw, st.chunks);
    }
    if (route == Route::Ignore || route == Route::Background) return false;
    if (route == Route::Clouds || route == Route::Sky) {
        if (!wantRecord) return false;
        // Native mask and dome are inputs to Bedrock's sky, not color
        // geometry for the pack. The pack reconstructs both at far depth.
        std::lock_guard<std::mutex> lock(renderMutex());
        if (route == Route::Clouds) ++worldFrame().cloudDraws;
        else ++worldFrame().domeDraws;
        return false;
    }
    if (route == Route::Sun || route == Route::Moon || route == Route::Stars) {
        id<MTLBuffer> b = snap.vb0;
        if (wantRecord && b && b.storageMode == MTLStorageModeShared && b.contents &&
            snap.vb0Offset <= b.length && b.length - snap.vb0Offset >= 0xd0) {
            float vb[52], ticks;
            std::memcpy(vb, static_cast<const uint8_t *>(b.contents) + snap.vb0Offset, sizeof(vb));
            const bool star = route == Route::Stars;
            if (star ? planBStarTime(vb+36,ticks) : planBDiscTime(vb,52,nullptr,route==Route::Moon,ticks)) {
                std::lock_guard<std::mutex> lock(renderMutex());
                auto &wf = worldFrame();
                if (star) wf.starTicks = ticks;
                else {
                    wf.discTicks = ticks;
                    wf.discName = route == Route::Moon ? "moon" : "sun";
                }
            }
        }
        return false;
    }
    const bool overlay = wantRecord && (route == Route::Overlay || route == Route::Weather ||
        route == Route::CutoutSprite) && cachedDesc.colorFormats[0] == g_res.worldColorFormat &&
        cachedDesc.depthFormat == MTLPixelFormatDepth32Float_Stencil8 &&
        cachedDesc.stencilFormat == cachedDesc.depthFormat && cachedDesc.sampleCount == 1 &&
        snap.fragTex0 && snap.fragBuf0 && !snap.fragBuf0IsBytes;
    const bool actor = wantRecord && route == Route::Actor &&
        snap.fragTex0.pixelFormat == MTLPixelFormatRGBA8Unorm && snap.vb0 && snap.fragBuf0 &&
        snap.vb0 == snap.fragBuf0 && snap.fragBuf0Offset >= snap.vb0Offset &&
        snap.fragBuf0Offset - snap.vb0Offset == kActorVertexGlobals &&
        snap.vb0.storageMode == MTLStorageModeShared && snap.vb0.contents &&
        snap.fragBuf0Offset <= snap.vb0Length && (snap.vb0Offset % 16) == 0 &&
        t == MTLPrimitiveTypeTriangle && count % 3 == 0;
    if (!descIsRenderChunk4Attr && !actor && !overlay) {
        if (planBActive) {
            st.skip.lastAttrCount.store(cachedDesc.vertexAttrCount, std::memory_order_relaxed);
            st.skip.lastVDNil.store(cachedDesc.vertexDescriptor == nil ? 1u : 0u, std::memory_order_relaxed);
        }
        return skipDraw(st.skip.attrMismatch);
    }
    PlanBDrawSignature sig{};
    sig.colorAttachmentCount = cachedDesc.colorAttachmentCount;
    sig.hasDepth = cachedDesc.hasDepth;
    sig.vb0Length = snap.vb0Length;
    sig.vb0Offset = static_cast<uint64_t>(snap.vb0Offset);
    sig.fb0Length = snap.fragBuf0Length;
    sig.fb0Offset = static_cast<uint64_t>(snap.fragBuf0Offset);
    sig.sameRingBuffer = (!snap.fragBuf0IsBytes && snap.vb0 != nil && snap.fragBuf0 != nil &&
                          (__bridge const void *)snap.vb0 == (__bridge const void *)snap.fragBuf0);
    sig.hasFt0_16x16 = (snap.fragTex0W == 16 && snap.fragTex0H == 16);
    sig.hasFt1_1024x1024 = isStandardTerrainAtlasSize(snap.fragTex1W, snap.fragTex1H);
    sig.indexCount = static_cast<uint32_t>(std::min<NSUInteger>(count, 0xFFFFFFFFu));
    const PlanBMatchResult match = (actor || overlay) ? PLANB_MATCH_RENDER_CHUNK : classifyPlanBDraw(sig);
    if (match == PLANB_SKIP_EMPTY_DRAW) return skipDraw(st.skip.skipEmpty);
    if (match == PLANB_SKIP_VV_MODE) return skipDraw(st.skip.skipVV);
    if (match == PLANB_SKIP_NO_DEPTH) return skipDraw(st.skip.skipNoDepth);
    if (match == PLANB_SKIP_TEXTURE_MISMATCH) {
        if (wantRecord && !snap.fragTex1) {
            planBRecordedSkippedNoTex().fetch_add(1, std::memory_order_relaxed);
        }
        return skipDraw(st.skip.skipTex);
    }
    if (match == PLANB_SKIP_BUFFER_MISMATCH) return skipDraw(st.skip.skipBuf);
    if (match != PLANB_MATCH_RENDER_CHUNK) return skipDraw(st.skip.skipBuf);

    // Passive camera matrix capture runs once/frame on first valid Standard RenderChunk
    // draw even when Plan B Mode == OFF so Java packs get live matrices.
    if (needCamCapture && !actor && !overlay) {
        planBTryCaptureLiveCamera(snap, curFrameId);
    }
    if (wantRecord && draw.writesDepth && route != Route::Water) {
        std::lock_guard<std::mutex> lock(renderMutex());
        worldFrame().pendingOpaqueDepth = true;
    }
    if (wantRecord) {
        id<MTLBuffer> vb0 = snap.vb0;
        id<MTLBuffer> vb1 = snap.vb1;
        id<MTLTexture> tex0 = snap.fragTex0;
        id<MTLTexture> tex1 = actor ? tex0 : snap.fragTex1;
        if (!tex1 && !overlay) {
            planBRecordedSkippedNoTex().fetch_add(1, std::memory_order_relaxed);
        } else if (vb0 && vb1 && ib && count > 0) {
            PlanBRecordedDraw rd{};
            rd.vb0 = vb0;
            rd.vb0Offset = snap.vb0Offset;
            rd.vb1 = vb1;
            rd.vb1Offset = snap.vb1Offset;
            rd.indexBuffer = ib;
            rd.indexBufferOffset = off;
            rd.indexType = it;
            rd.indexCount = count;
            rd.primitiveType = t;
            rd.instanceCount = instanceCount;
            rd.baseVertex = baseVertex;
            rd.baseInstance = baseInstance;
            rd.tex0 = tex0;
            rd.tex1 = tex1;
            rd.route = route;
            if (overlay) {
                rd.tex2 = snap.fragTex2;
                for (unsigned i=0; i<3; ++i) rd.samplers[i] = snap.samplers[i];
                rd.overlayPSO = origPSO;
                rd.overlayFragment = snap.fragBuf0;
                rd.overlayOffset = snap.fragBuf0Offset;
            } else if (actor) {
                rd.tex0 = nil;
                const auto *block = reinterpret_cast<const float *>(
                    static_cast<const uint8_t *>(vb0.contents) + snap.vb0Offset);
                rd.poseCount = static_cast<uint8_t>(planBActorPoseCount(block, kActorVertexGlobals));
                if (!rd.poseCount) return false;
            }
            rd.drawKind = static_cast<uint8_t>(kind);
            rd.cullMode = snap.cullMode;
            rd.frontFacingWinding = snap.frontFacingWinding;
            std::lock_guard<std::mutex> lock(planBRecordedDrawsMutex());
            auto &vec = planBRecordedDrawsVec();
            if (vec.size() < kPlanBMaxRecordedDraws) {
                vec.push_back(std::move(rd));
            }
        }
    }
    if (!planBActive) return false;

    id<MTLRenderPipelineState> planBPso = planBGetOrBuildPSO(origPSO, ((id<MTLRenderCommandEncoder>)enc).device);
    if (!planBPso) return skipDraw(st.skip.psoNil);

    metalrtx::PlanBDrawUniforms du{};
    du.mode = static_cast<uint32_t>(mode);
    const bool isBlended = (cachedDesc.blendingEnabled[0] != NO);
    du.isAlphaTest = route == Route::Cutout;
    du.alphaRef = isBlended ? 0.05f : 0.5f;
    du.pad = 0.0f;
    planBDrawSun(snap, du.sunDirView);
    du.sunColor[0] = 1.0f; du.sunColor[1] = 0.96f; du.sunColor[2] = 0.88f; du.sunColor[3] = 1.0f;
    du.ambientColor[0] = 0.25f; du.ambientColor[1] = 0.30f; du.ambientColor[2] = 0.38f; du.ambientColor[3] = 1.0f;

    {
        PlanBDrawHookGuard guard;
        [enc setRenderPipelineState:planBPso];
        [enc setFragmentBytes:&du length:sizeof(du) atIndex:0];
    }
    switch (kind) {
        case PlanBIndexedDrawKind::kPlain:
            reinterpret_cast<void (*)(id, SEL, MTLPrimitiveType, NSUInteger, MTLIndexType, id<MTLBuffer>, NSUInteger)>(orig)(
                enc, _cmd, t, count, it, ib, off);
            break;
        case PlanBIndexedDrawKind::kInst:
            reinterpret_cast<void (*)(id, SEL, MTLPrimitiveType, NSUInteger, MTLIndexType, id<MTLBuffer>, NSUInteger, NSUInteger)>(orig)(
                enc, _cmd, t, count, it, ib, off, instanceCount);
            break;
        case PlanBIndexedDrawKind::kInstBase:
            reinterpret_cast<void (*)(id, SEL, MTLPrimitiveType, NSUInteger, MTLIndexType, id<MTLBuffer>, NSUInteger, NSUInteger, NSInteger, NSUInteger)>(orig)(
                enc, _cmd, t, count, it, ib, off, instanceCount, baseVertex, baseInstance);
            break;
    }
    {
        PlanBDrawHookGuard guard;
        if (origPSO) [enc setRenderPipelineState:origPSO];
        id<MTLBuffer> restoreBuf = snap.fragBuf0;
        if (snap.fragBuf0IsBytes) {
            NSUInteger restoreLen = static_cast<NSUInteger>(std::min<uint64_t>(snap.fragBuf0Length, sizeof(snap.fragBuf0Bytes)));
            [enc setFragmentBytes:snap.fragBuf0Bytes length:restoreLen atIndex:0];
        } else if (restoreBuf) {
            [enc setFragmentBuffer:restoreBuf offset:snap.fragBuf0Offset atIndex:0];
        } else {
            [enc setFragmentBuffer:nil offset:0 atIndex:0];
        }
    }
    planBHookedDraws().fetch_add(1, std::memory_order_relaxed);
    planBLiveFrameHookedDraws().fetch_add(1, std::memory_order_relaxed);
    planBMaybeEmitTelemetry(mode, du.sunDirView);
    return true;
}

extern "C" const char *MetalRTXPlanBGetSkipDiagnostics(uint32_t *descs, uint32_t *lastAttrCount) {
    PlanBRuntimeState &st = planBState();
    PlanBSkipSnapshot snap{};
    uint32_t currentDescCount = 0;
    {
        std::lock_guard<std::recursive_mutex> lock(st.mutex);
        snap = st.lastSkip;
        currentDescCount = static_cast<uint32_t>(st.descs.size());
    }
    if (descs) *descs = currentDescCount;
    if (lastAttrCount) *lastAttrCount = snap.lastAttrCount;
    return planBTopSkipReason(snap);
}

extern "C" void MetalRTXPlanBGetDiagnostics(uint32_t *lastFrameHookedDraws,
                                             uint32_t *totalPsoCached,
                                             int32_t *psoCompileStatus,
                                             bool *detectedVV) {
    if (lastFrameHookedDraws) *lastFrameHookedDraws = planBLastFrameHookedDraws().load(std::memory_order_relaxed);
    if (totalPsoCached) *totalPsoCached = planBTotalPsoCached().load(std::memory_order_relaxed);
    if (psoCompileStatus) *psoCompileStatus = planBPsoCompileStatus().load(std::memory_order_relaxed);
    if (detectedVV) {
        *detectedVV = planBDetectedVVAtomic().load(std::memory_order_relaxed) ||
                      planBLastFrameDetectedVVAtomic().load(std::memory_order_relaxed);
    }
}

extern "C" int MetalRTXPlanBGetMode(void) {
    return planBModeAtomic().load(std::memory_order_relaxed);
}
// PLAN_B_PHASE1B_END

// Called only from the existing frame-dump branch. Copy the immutable PSO
// description before taking the capture lock to avoid reversing lock order.
static NSDictionary *dumpPipelineLayout(id<MTLRenderPipelineState> state, bool &renderChunk, bool &actor) {
    PlanBPSODescCache p{};
    {
        std::lock_guard<std::recursive_mutex> lock(planBState().mutex);
        auto it = planBState().descs.find(reinterpret_cast<uintptr_t>((__bridge void *)state));
        if (it == planBState().descs.end()) return nil;
        p = it->second;
    }
    renderChunk = p.isRenderChunk4Attr;
    actor = p.actorStream;
    NSMutableArray *attributes = [NSMutableArray array];
    if (p.vertexDescriptor) {
        for (NSUInteger i = 0; i < 31; ++i) {
            MTLVertexAttributeDescriptor *a = p.vertexDescriptor.attributes[i];
            if (a.format == MTLVertexFormatInvalid || a.bufferIndex >= 31) continue;
            MTLVertexBufferLayoutDescriptor *layout = p.vertexDescriptor.layouts[a.bufferIndex];
            [attributes addObject:@{@"index": @(i), @"format": @(a.format), @"offset": @(a.offset),
                @"buffer": @(a.bufferIndex), @"stride": @(layout.stride), @"step": @(layout.stepFunction),
                @"rate": @(layout.stepRate)}];
        }
    }
    NSMutableArray *blend = [NSMutableArray array];
    for (NSUInteger i = 0; i < kPlanBMaxColorAttachments; ++i) {
        if (p.colorFormats[i] == MTLPixelFormatInvalid) continue;
        [blend addObject:@{@"slot": @(i), @"format": @(p.colorFormats[i]), @"enabled": @(p.blendingEnabled[i]),
            @"rgbOp": @(p.rgbBlendOp[i]), @"alphaOp": @(p.alphaBlendOp[i]), @"writeMask": @(p.writeMask[i]),
            @"srcRGB": @(p.srcRGBBlend[i]), @"dstRGB": @(p.dstRGBBlend[i]),
            @"srcAlpha": @(p.srcAlphaBlend[i]), @"dstAlpha": @(p.dstAlphaBlend[i])}];
    }
    return @{@"vertexAttributes": attributes, @"hasDescriptor": @(p.vertexDescriptor != nil),
             @"blend": blend, @"depthFormat": @(p.depthFormat), @"stencilFormat": @(p.stencilFormat)};
}

void mrx_setRenderPipelineState(id self, SEL _cmd, id<MTLRenderPipelineState> state) {
    if (g_planBInDrawHook) {
        IMP orig = getOrigImp(self, _cmd);
        if (orig) reinterpret_cast<void (*)(id, SEL, id<MTLRenderPipelineState>)>(orig)(self, _cmd, state);
        return;
    }
    planBRecordPipeline(self, state);
    if (isCapturingFrame().load(std::memory_order_acquire)) {
        std::string label = state ? fromNSString(state.label) : std::string{};
        uint64_t hash = state ? hashPipelineState((__bridge const void *)state, label) : 0;
        bool renderChunk = false, actor = false;
        NSDictionary *layout = dumpPipelineLayout(state, renderChunk, actor);
        std::lock_guard<std::mutex> lock(captureMutex());
        auto it = activeEncoders().find(reinterpret_cast<uintptr_t>((__bridge void *)self));
        if (it != activeEncoders().end()) {
            it->second.pipelineLabel = std::move(label);
            it->second.pipelineHash = hash;
            it->second.layout = layout;
            it->second.renderChunk = renderChunk;
            it->second.actor = actor;
        }
    }
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, id<MTLRenderPipelineState>)>(orig)(self, _cmd, state);
}

void mrx_setCullMode(id self, SEL _cmd, MTLCullMode cullMode) {
    if (g_planBInDrawHook) {
        IMP orig = getOrigImp(self, _cmd);
        if (orig) reinterpret_cast<void (*)(id, SEL, MTLCullMode)>(orig)(self, _cmd, cullMode);
        return;
    }
    planBRecordCullMode(self, cullMode);
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, MTLCullMode)>(orig)(self, _cmd, cullMode);
}

void mrx_setFrontFacingWinding(id self, SEL _cmd, MTLWinding frontFacingWinding) {
    if (g_planBInDrawHook) {
        IMP orig = getOrigImp(self, _cmd);
        if (orig) reinterpret_cast<void (*)(id, SEL, MTLWinding)>(orig)(self, _cmd, frontFacingWinding);
        return;
    }
    planBRecordFrontFacingWinding(self, frontFacingWinding);
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, MTLWinding)>(orig)(self, _cmd, frontFacingWinding);
}

void sniffChunkUniformLocked(ActiveEncoderState &enc,
                             bool isVertex,
                             NSUInteger index,
                             const void *rawPtr,
                             NSUInteger byteLen,
                             NSUInteger offset,
                             NSUInteger storageMode,
                             bool isBytes) {
    FrameDump &cur = currentFrame();
    if (enc.passVectorIndex >= cur.passes.size()) return;
    PassSnapshot &pass = cur.passes[enc.passVectorIndex];
    if (!enc.renderChunk || !enc.worldPass || pass.totalDrawCalls >= 3 || cur.uniformSamples.size() >= 48) return;

    UniformSample us;
    us.passIndex = pass.passIndex;
    us.drawIndex = static_cast<uint32_t>(pass.totalDrawCalls);
    us.stage = isVertex ? "vertex" : "fragment";
    us.index = static_cast<uint32_t>(index);
    us.length = static_cast<uint64_t>(byteLen);
    us.offset = static_cast<uint64_t>(offset);
    us.storageMode = storageMode;
    us.isBytes = isBytes;

    if (rawPtr && byteLen >= 4) {
        size_t floatCount = std::min<size_t>(static_cast<size_t>(byteLen / 4), 64);
        const auto *fp = static_cast<const float *>(rawPtr);
        us.floats.reserve(floatCount);
        for (size_t i = 0; i < floatCount; ++i) {
            float v = fp[i];
            if (!std::isfinite(v)) us.nonFiniteCount++;
            us.floats.push_back(v);
        }
    }
    cur.uniformSamples.push_back(std::move(us));
}

void trackBufferSlot(id self, bool isVertex, id<MTLBuffer> buffer, NSUInteger offset, NSUInteger index, bool isBytes, NSUInteger bytesLen, const void *bytesPtr = nullptr) {
    if (!isCapturingFrame().load(std::memory_order_acquire) || index >= kMaxTrackedSlots) return;
    uint64_t len = isBytes ? static_cast<uint64_t>(bytesLen) : (buffer ? static_cast<uint64_t>(buffer.length) : 0);
    bool bound = isBytes ? (bytesLen > 0) : (buffer != nil);
    std::lock_guard<std::mutex> lock(captureMutex());
    auto it = activeEncoders().find(reinterpret_cast<uintptr_t>((__bridge void *)self));
    if (it == activeEncoders().end()) return;
    BufferBinding &slot = isVertex ? it->second.vertexBuffers[index] : it->second.fragmentBuffers[index];
    slot = BufferBinding{static_cast<uint32_t>(index), len, static_cast<uint64_t>(offset), isBytes, bound};
    if (it->second.worldPass) {
        if (isVertex && index == 1) it->second.actorVB1 = buffer;
        if (!isVertex && index == 0) it->second.actorFB0 = buffer;
    }
    if (isVertex && index == 0 && it->second.worldPass) {
        it->second.vb0 = buffer;
        it->second.inlineVB0 = (isBytes && bytesPtr && bytesLen)
            ? [NSData dataWithBytes:bytesPtr length:std::min<NSUInteger>(bytesLen, 256)] : nil;
    }

    if (isBytes && bytesPtr && bytesLen > 0) {
        sniffChunkUniformLocked(it->second, isVertex, index, bytesPtr, bytesLen, 0, MTLStorageModeShared, true);
    } else if (!isBytes && buffer && buffer.storageMode != MTLStorageModePrivate && offset < buffer.length) {
        const void *contents = buffer.contents;
        if (contents) {
            const uint8_t *base = static_cast<const uint8_t *>(contents) + offset;
            sniffChunkUniformLocked(it->second, isVertex, index, base, buffer.length - offset, offset,
                                    static_cast<NSUInteger>(buffer.storageMode), false);
        }
    }
}

static bool tryExtractVVPerspectiveProj(const float mIn[16],
                                        NSUInteger gbufW,
                                        NSUInteger gbufH,
                                        float outGL[16],
                                        float invOutGL[16],
                                        std::string &note) {
    for (int i = 0; i < 16; ++i) {
        if (!std::isfinite(mIn[i])) return false;
    }
    bool transposed = false;
    float m[16];
    const bool colPersp = (std::fabs(std::fabs(mIn[11]) - 1.0f) < 0.01f && std::fabs(mIn[15]) < 0.01f);
    const bool rowPersp = (std::fabs(std::fabs(mIn[14]) - 1.0f) < 0.01f && std::fabs(mIn[15]) < 0.01f);
    if (colPersp) {
        std::memcpy(m, mIn, sizeof(m));
    } else if (rowPersp) {
        transposed = true;
        for (int r = 0; r < 4; ++r) {
            for (int c = 0; c < 4; ++c) m[c * 4 + r] = mIn[r * 4 + c];
        }
    } else {
        return false;
    }

    if (m[0] <= 0.1f || m[0] >= 8.0f || m[5] <= 0.1f || m[5] >= 8.0f) return false;
    if (std::fabs(m[1]) > 0.02f || std::fabs(m[2]) > 0.02f || std::fabs(m[3]) > 0.02f ||
        std::fabs(m[4]) > 0.02f || std::fabs(m[6]) > 0.02f || std::fabs(m[7]) > 0.02f ||
        std::fabs(m[12]) > 0.02f || std::fabs(m[13]) > 0.02f ||
        std::fabs(m[8]) > 0.05f || std::fabs(m[9]) > 0.05f ||
        std::fabs(m[14]) < 1e-5f) {
        return false;
    }

    std::memcpy(outGL, m, sizeof(float) * 16);
    const char *zKind = "GL[-1,1]";
    if (std::fabs(m[10]) < 0.05f && m[14] > 0.0f) {
        // Reverse-Z Metal [0,1] (inf far, near -> 1.0) -> OpenGL [-1,1] (z_gl = 1 - 2 * z_m).
        outGL[2]  = m[3]  - 2.0f * m[2];
        outGL[6]  = m[7]  - 2.0f * m[6];
        outGL[10] = m[11] - 2.0f * m[10];
        outGL[14] = m[15] - 2.0f * m[14];
        zKind = "MetalRevZ->GL";
    } else if (std::fabs(m[10]) >= 0.05f &&
               (((m[11] < 0.0f) && (m[10] < 0.0f) && (m[14] < 0.0f) && ((m[14] / m[11]) < 0.045f)) ||
                ((m[11] > 0.0f) && (m[10] > 0.0f) && (m[14] < 0.0f)))) {
        // Standard-Z Metal [0,1] (RH: m11<0,m10<0,m14<0; LH: m11>0,m10>0,m14<0) -> OpenGL [-1,1] (z_gl = 2 * z_m - 1).
        outGL[2]  = 2.0f * m[2]  - m[3];
        outGL[6]  = 2.0f * m[6]  - m[7];
        outGL[10] = 2.0f * m[10] - m[11];
        outGL[14] = 2.0f * m[14] - m[15];
        zKind = "MetalStdZ->GL";
    }

    // Validate FOV [25..135] deg, near > 0, and aspect matching gbufW/gbufH (+-15%) when known.
    const float fovDeg = 2.0f * std::atan(1.0f / outGL[5]) * (180.0f / 3.14159265358979323846f);
    if (!std::isfinite(fovDeg) || fovDeg < 25.0f || fovDeg > 135.0f) return false;
    if (gbufW >= 1024 && gbufH >= 512) {
        const float expectedAspect = static_cast<float>(gbufW) / static_cast<float>(gbufH);
        const float projAspect = outGL[5] / std::max(outGL[0], 1e-5f);
        const float ratio = projAspect / expectedAspect;
        if (ratio < 0.85f || ratio > 1.15f) return false;
    }
    const float nearDenom = outGL[10] - outGL[11];
    if (std::fabs(nearDenom) > 1e-4f) {
        const float derivedNear = std::fabs(outGL[14] / nearDenom);
        if (!std::isfinite(derivedNear) || derivedNear <= 0.001f || derivedNear > 10.0f) return false;
    }
    if (!invertMatrix4x4(outGL, invOutGL)) return false;

    // Verify invProj * proj ~= I (max element error < 1e-2).
    float maxErr = 0.0f;
    for (int r = 0; r < 4; ++r) {
        for (int c = 0; c < 4; ++c) {
            float acc = 0.0f;
            for (int k = 0; k < 4; ++k) acc += invOutGL[k * 4 + r] * outGL[c * 4 + k];
            float target = (r == c) ? 1.0f : 0.0f;
            maxErr = std::max(maxErr, std::fabs(acc - target));
        }
    }
    if (!std::isfinite(maxErr) || maxErr > 1e-2f) return false;

    char buf[160];
    std::snprintf(buf, sizeof(buf), "%s,%s,fov=%.1f,diag=(%.3f,%.3f,%.3f,%.3f)",
                  transposed ? "rowMajor" : "colMajor", zKind, fovDeg,
                  outGL[0], outGL[5], outGL[10], outGL[14]);
    note = buf;
    return true;
}

static bool tryExtractVVOrthonormalRot3x3(const float m[16], float outRows[9]) {
    for (int i = 0; i < 16; ++i) {
        if (!std::isfinite(m[i])) return false;
    }
    if (std::fabs(m[3]) > 0.05f || std::fabs(m[7]) > 0.05f || std::fabs(m[11]) > 0.05f ||
        std::fabs(m[15] - 1.0f) > 0.05f) {
        return false;
    }
    const float c0[3] = {m[0], m[1], m[2]};
    const float c1[3] = {m[4], m[5], m[6]};
    const float c2[3] = {m[8], m[9], m[10]};
    auto lenSq = [](const float *v) { return v[0]*v[0] + v[1]*v[1] + v[2]*v[2]; };
    auto dot3  = [](const float *a, const float *b) { return a[0]*b[0] + a[1]*b[1] + a[2]*b[2]; };
    float l0 = lenSq(c0), l1 = lenSq(c1), l2 = lenSq(c2);
    if (l0 < 0.90f || l0 > 1.10f || l1 < 0.90f || l1 > 1.10f || l2 < 0.90f || l2 > 1.10f) return false;
    if (std::fabs(dot3(c0, c1)) > 0.05f || std::fabs(dot3(c0, c2)) > 0.05f || std::fabs(dot3(c1, c2)) > 0.05f) {
        return false;
    }
    const float det = c0[0] * (c1[1]*c2[2] - c1[2]*c2[1]) -
                      c1[0] * (c0[1]*c2[2] - c0[2]*c2[1]) +
                      c2[0] * (c0[1]*c1[2] - c0[2]*c1[1]);
    if (det < 0.92f || det > 1.08f) return false;
    // Reject exact identity matrices.
    if (std::fabs(m[0] - 1.0f) < 1e-4f && std::fabs(m[5] - 1.0f) < 1e-4f && std::fabs(m[10] - 1.0f) < 1e-4f &&
        std::fabs(m[1]) < 1e-4f && std::fabs(m[2]) < 1e-4f && std::fabs(m[4]) < 1e-4f &&
        std::fabs(m[6]) < 1e-4f && std::fabs(m[8]) < 1e-4f && std::fabs(m[9]) < 1e-4f) {
        return false;
    }
    // Reject degenerate up vector (camera looking straight up/down has up.z ~= +-1, normal has up.y > 0.05).
    if (std::fabs(m[5]) <= 0.05f && std::fabs(m[6]) <= 0.05f) return false;
    // Store row-major 3x3 rows (matching populateFrameAndExtendedUniforms' mv assembly).
    outRows[0] = m[0]; outRows[1] = m[4]; outRows[2] = m[8];
    outRows[3] = m[1]; outRows[4] = m[5]; outRows[5] = m[9];
    outRows[6] = m[2]; outRows[7] = m[6]; outRows[8] = m[10];
    return true;
}

static bool tryExtractVVShadowCascade0(const float f[],
                                       size_t availFloats,
                                       float outMV[16],
                                       float outMVInv[16],
                                       float outProj[16],
                                       float outProjInv[16],
                                       size_t &outOffset) {
    if (availFloats < 88) return false;
    const size_t end = std::min<size_t>(availFloats, 128);
    for (size_t base = 72; base + 16 <= end; base += 4) {
        const float *mIn = &f[base];
        bool finite = true;
        for (int i = 0; i < 16; ++i) {
            if (!std::isfinite(mIn[i])) { finite = false; break; }
        }
        if (!finite) continue;
        float m[16];
        const bool colAffine = (std::fabs(mIn[3]) < 0.02f && std::fabs(mIn[7]) < 0.02f &&
                                std::fabs(mIn[11]) < 0.02f && std::fabs(mIn[15] - 1.0f) < 0.02f);
        const bool rowAffine = (std::fabs(mIn[12]) < 0.02f && std::fabs(mIn[13]) < 0.02f &&
                                std::fabs(mIn[14]) < 0.02f && std::fabs(mIn[15] - 1.0f) < 0.02f);
        if (colAffine) {
            std::memcpy(m, mIn, sizeof(m));
        } else if (rowAffine) {
            for (int r = 0; r < 4; ++r) {
                for (int c = 0; c < 4; ++c) m[c * 4 + r] = mIn[r * 4 + c];
            }
        } else {
            continue;
        }
        // Extract rows of upper 3x3 (orthogonal scaled axes of orthographic shadow VP).
        float r0[3] = {m[0], m[4], m[8]};
        float r1[3] = {m[1], m[5], m[9]};
        float r2[3] = {m[2], m[6], m[10]};
        auto len = [](const float *v) { return std::sqrt(v[0]*v[0] + v[1]*v[1] + v[2]*v[2]); };
        auto dot3 = [](const float *a, const float *b) { return a[0]*b[0] + a[1]*b[1] + a[2]*b[2]; };
        float sx = len(r0), sy = len(r1), sz = len(r2);
        if (sx < 1e-5f || sx > 10.0f || sy < 1e-5f || sy > 10.0f || sz < 1e-5f || sz > 10.0f) continue;
        float u0[3] = {r0[0]/sx, r0[1]/sx, r0[2]/sx};
        float u1[3] = {r1[0]/sy, r1[1]/sy, r1[2]/sy};
        float u2[3] = {r2[0]/sz, r2[1]/sz, r2[2]/sz};
        if (std::fabs(dot3(u0, u1)) > 0.10f || std::fabs(dot3(u0, u2)) > 0.10f || std::fabs(dot3(u1, u2)) > 0.10f) {
            continue;
        }
        float tmpInv[16];
        if (!invertMatrix4x4(m, tmpInv)) continue;

        setIdentity4x4(outMV);
        outMV[0] = u0[0]; outMV[4] = u0[1]; outMV[8]  = u0[2];
        outMV[1] = u1[0]; outMV[5] = u1[1]; outMV[9]  = u1[2];
        outMV[2] = u2[0]; outMV[6] = u2[1]; outMV[10] = u2[2];
        outMV[12] = m[12] / sx;
        outMV[13] = m[13] / sy;
        outMV[14] = m[14] / sz;
        if (!invertMatrix4x4(outMV, outMVInv)) continue;

        std::memset(outProj, 0, sizeof(float) * 16);
        outProj[0]  = sx;
        outProj[5]  = sy;
        outProj[10] = 2.0f * sz;  // Metal [0,1] -> OpenGL [-1,1]
        outProj[14] = -1.0f;
        outProj[15] = 1.0f;
        if (!invertMatrix4x4(outProj, outProjInv)) continue;
        outOffset = base;
        return true;
    }
    return false;
}

// Strict gameplay projection lock (METALRTX_V2_RE_SPEC.md Section 1.5):
// Requires proj[1][1] in (1.0, 2.0) and FOV in [50..110] deg, permanently locking onto
// Bedrock's 75.0 deg gameplay camera and rejecting 121 deg / UI / ortho / shadow matrices.
static bool tryExtractVVGameplayProj(const float mIn[16],
                                     NSUInteger gbufW,
                                     NSUInteger gbufH,
                                     float outGL[16],
                                     float invOutGL[16],
                                     float &outFovDeg,
                                     std::string &note) {
    for (int i = 0; i < 16; ++i) {
        if (!std::isfinite(mIn[i])) return false;
    }
    const bool colPersp = (std::fabs(std::fabs(mIn[11]) - 1.0f) < 0.02f && std::fabs(mIn[15]) < 0.02f);
    if (!colPersp) return false;
    const float *m = mIn;
    if (m[5] <= 1.0f || m[5] >= 2.0f) return false;
    if (m[0] <= 0.35f || m[0] >= 4.0f) return false;
    if (std::fabs(m[1]) > 0.02f || std::fabs(m[2]) > 0.02f || std::fabs(m[3]) > 0.02f ||
        std::fabs(m[4]) > 0.02f || std::fabs(m[6]) > 0.02f || std::fabs(m[7]) > 0.02f ||
        std::fabs(m[12]) > 0.02f || std::fabs(m[13]) > 0.02f ||
        std::fabs(m[8]) > 0.05f || std::fabs(m[9]) > 0.05f ||
        std::fabs(m[14]) < 1e-5f) {
        return false;
    }
    std::memcpy(outGL, m, sizeof(float) * 16);
    const char *zKind = "GL[-1,1]";
    if (std::fabs(m[10]) < 0.05f && m[14] > 0.0f) {
        outGL[2]  = m[3]  - 2.0f * m[2];
        outGL[6]  = m[7]  - 2.0f * m[6];
        outGL[10] = m[11] - 2.0f * m[10];
        outGL[14] = m[15] - 2.0f * m[14];
        zKind = "MetalRevZ->GL";
    } else if (std::fabs(m[10]) >= 0.05f &&
               (((m[11] < 0.0f) && (m[10] < 0.0f) && (m[14] < 0.0f) && ((m[14] / m[11]) < 0.045f)) ||
                ((m[11] > 0.0f) && (m[10] > 0.0f) && (m[14] < 0.0f)))) {
        outGL[2]  = 2.0f * m[2]  - m[3];
        outGL[6]  = 2.0f * m[6]  - m[7];
        outGL[10] = 2.0f * m[10] - m[11];
        outGL[14] = 2.0f * m[14] - m[15];
        zKind = "MetalStdZ->GL";
    }
    const float fovDeg = 2.0f * std::atan(1.0f / outGL[5]) * (180.0f / 3.14159265358979323846f);
    if (!std::isfinite(fovDeg) || fovDeg < 50.0f || fovDeg > 110.0f) return false;
    if (gbufW >= 1024 && gbufH >= 512) {
        const float expectedAspect = static_cast<float>(gbufW) / static_cast<float>(gbufH);
        const float projAspect = outGL[5] / std::max(outGL[0], 1e-5f);
        const float ratio = projAspect / expectedAspect;
        if (ratio < 0.80f || ratio > 1.25f) return false;
    }
    if (!invertMatrix4x4(outGL, invOutGL)) return false;
    float maxErr = 0.0f;
    for (int r = 0; r < 4; ++r) {
        for (int c = 0; c < 4; ++c) {
            float acc = 0.0f;
            for (int k = 0; k < 4; ++k) acc += invOutGL[k * 4 + r] * outGL[c * 4 + k];
            maxErr = std::max(maxErr, std::fabs(acc - ((r == c) ? 1.0f : 0.0f)));
        }
    }
    if (!std::isfinite(maxErr) || maxErr > 1e-2f) return false;
    outFovDeg = fovDeg;
    char buf[160];
    std::snprintf(buf, sizeof(buf), "0x290,%s,fov=%.1f,diag=(%.3f,%.3f,%.3f,%.3f)",
                  zKind, fovDeg, outGL[0], outGL[5], outGL[10], outGL[14]);
    note = buf;
    return true;
}

static bool isValidColMajorView3x3(const float m[16], float outRows[9]) {
    for (int i = 0; i < 16; ++i) {
        if (!std::isfinite(m[i])) return false;
    }
    if (std::fabs(m[3]) > 0.05f || std::fabs(m[7]) > 0.05f || std::fabs(m[11]) > 0.05f ||
        std::fabs(m[15] - 1.0f) > 0.05f) {
        return false;
    }
    const float c0[3] = {m[0], m[1], m[2]};
    const float c1[3] = {m[4], m[5], m[6]};
    const float c2[3] = {m[8], m[9], m[10]};
    auto lenSq = [](const float *v) { return v[0]*v[0] + v[1]*v[1] + v[2]*v[2]; };
    auto dot3  = [](const float *a, const float *b) { return a[0]*b[0] + a[1]*b[1] + a[2]*b[2]; };
    float l0 = lenSq(c0), l1 = lenSq(c1), l2 = lenSq(c2);
    if (l0 < 0.90f || l0 > 1.10f || l1 < 0.90f || l1 > 1.10f || l2 < 0.90f || l2 > 1.10f) return false;
    if (std::fabs(dot3(c0, c1)) > 0.05f || std::fabs(dot3(c0, c2)) > 0.05f || std::fabs(dot3(c1, c2)) > 0.05f) {
        return false;
    }
    const float det = c0[0] * (c1[1]*c2[2] - c1[2]*c2[1]) -
                      c1[0] * (c0[1]*c2[2] - c0[2]*c2[1]) +
                      c2[0] * (c0[1]*c1[2] - c0[2]*c1[1]);
    if (det < 0.92f || det > 1.08f) return false;
    // Allows identity when player faces straight along -Z on verified _Global 0x250.
    outRows[0] = m[0]; outRows[1] = m[4]; outRows[2] = m[8];
    outRows[3] = m[1]; outRows[4] = m[5]; outRows[5] = m[9];
    outRows[6] = m[2]; outRows[7] = m[6]; outRows[8] = m[10];
    return true;
}

struct VVGlobalP06Data {
    bool hasProj = false;
    float proj[16] = {};
    float invProj[16] = {};
    float fovDeg = 0.0f;
    bool hasView = false;
    float view[16] = {};
    float viewRows[9] = {};
    bool hasViewProj = false;
    float viewProj[16] = {};
    bool hasPrevViewProj = false;
    float prevViewProj[16] = {};
    bool hasCamPos = false;
    float camPos[3] = {};
    bool hasLight = false;
    float lightColor[4] = {};
    float lightDir[3] = {};
    std::string projNote;
};

static bool tryExtractVVGlobalP06(const uint8_t *raw,
                                  size_t byteLen,
                                  NSUInteger gbufW,
                                  NSUInteger gbufH,
                                  bool isFragment,
                                  VVGlobalP06Data &out) {
    if (!raw || byteLen < kP06GlobalMinBytes) return false;
    float projRaw[16] = {}, invProjRaw[16] = {}, viewRaw[16] = {}, invViewRaw[16] = {};
    float vpRaw[16] = {}, invVpRaw[16] = {}, prevVPRaw[16] = {};
    std::memcpy(projRaw,    raw + kP06OffProj,         64);
    std::memcpy(invProjRaw, raw + kP06OffInvProj,      64);
    std::memcpy(viewRaw,    raw + kP06OffView,         64);
    std::memcpy(invViewRaw, raw + kP06OffInvView,      64);
    std::memcpy(vpRaw,      raw + kP06OffViewProj,     64);
    std::memcpy(invVpRaw,   raw + kP06OffInvViewProj,  64);
    std::memcpy(prevVPRaw,  raw + kP06OffPrevViewProj, 64);
    (void)invProjRaw;
    (void)invVpRaw;

    if (tryExtractVVGameplayProj(projRaw, gbufW, gbufH, out.proj, out.invProj, out.fovDeg, out.projNote)) {
        out.hasProj = true;
    } else {
        return false; // Require verified 75 deg / [50..110] gameplay u_proj at 0x290 so random buffers never match.
    }
    if (isValidColMajorView3x3(viewRaw, out.viewRows)) {
        std::memcpy(out.view, viewRaw, 64);
        out.hasView = true;
    }
    bool vpOk = true, pvpOk = true;
    for (int i = 0; i < 16; ++i) {
        if (!std::isfinite(vpRaw[i])) vpOk = false;
        if (!std::isfinite(prevVPRaw[i])) pvpOk = false;
    }
    if (vpOk) {
        std::memcpy(out.viewProj, vpRaw, 64);
        out.hasViewProj = true;
    }
    if (pvpOk) {
        std::memcpy(out.prevViewProj, prevVPRaw, 64);
        out.hasPrevViewProj = true;
    }
    if (std::isfinite(invViewRaw[12]) && std::isfinite(invViewRaw[13]) && std::isfinite(invViewRaw[14]) &&
        std::fabs(invViewRaw[15] - 1.0f) < 0.05f) {
        float mag = std::fabs(invViewRaw[12]) + std::fabs(invViewRaw[13]) + std::fabs(invViewRaw[14]);
        if (mag < 1e7f) {
            out.camPos[0] = invViewRaw[12];
            out.camPos[1] = invViewRaw[13];
            out.camPos[2] = invViewRaw[14];
            out.hasCamPos = true;
        }
    }
    if (isFragment) {
        float lc[4] = {}, ld[4] = {};
        std::memcpy(lc, raw + kP06OffLightDiffuse,  16);
        std::memcpy(ld, raw + kP06OffLightWorldDir, 16);
        float dLenSq = ld[0]*ld[0] + ld[1]*ld[1] + ld[2]*ld[2];
        if (std::isfinite(lc[0]) && std::isfinite(lc[1]) && std::isfinite(lc[2]) &&
            std::isfinite(dLenSq) && dLenSq > 0.01f && dLenSq < 100.0f) {
            float invL = 1.0f / std::sqrt(dLenSq);
            out.lightColor[0] = lc[0]; out.lightColor[1] = lc[1]; out.lightColor[2] = lc[2]; out.lightColor[3] = lc[3];
            out.lightDir[0] = ld[0] * invL; out.lightDir[1] = ld[1] * invL; out.lightDir[2] = ld[2] * invL;
            out.hasLight = true;
        }
    }
    return true;
}

struct VVGlobalDirLightData {
    bool hasShadow0 = false;
    float shadowMV[16] = {};
    float shadowMVInv[16] = {};
    float shadowProj[16] = {};
    float shadowProjInv[16] = {};
    bool hasShadowDir = false;
    float shadowDir[3] = {};
    bool hasLightDir = false;
    float lightDir[3] = {};
    float lightColor[4] = {};
    bool hasProj = false;
    float proj[16] = {};
    float invProj[16] = {};
    float fovDeg = 0.0f;
    bool hasView = false;
    float view[16] = {};
    float viewRows[9] = {};
    std::string projNote;
};

static bool decomposeOrthoShadowVP(const float mIn[16],
                                   float outMV[16],
                                   float outMVInv[16],
                                   float outProj[16],
                                   float outProjInv[16]) {
    for (int i = 0; i < 16; ++i) {
        if (!std::isfinite(mIn[i])) return false;
    }
    const bool colAffine = (std::fabs(mIn[3]) < 0.02f && std::fabs(mIn[7]) < 0.02f &&
                            std::fabs(mIn[11]) < 0.02f && std::fabs(mIn[15] - 1.0f) < 0.02f);
    if (!colAffine) return false;
    float r0[3] = {mIn[0], mIn[4], mIn[8]};
    float r1[3] = {mIn[1], mIn[5], mIn[9]};
    float r2[3] = {mIn[2], mIn[6], mIn[10]};
    auto len  = [](const float *v) { return std::sqrt(v[0]*v[0] + v[1]*v[1] + v[2]*v[2]); };
    auto dot3 = [](const float *a, const float *b) { return a[0]*b[0] + a[1]*b[1] + a[2]*b[2]; };
    float sx = len(r0), sy = len(r1), sz = len(r2);
    if (sx < 1e-5f || sx > 10.0f || sy < 1e-5f || sy > 10.0f || sz < 1e-5f || sz > 10.0f) return false;
    float u0[3] = {r0[0]/sx, r0[1]/sx, r0[2]/sx};
    float u1[3] = {r1[0]/sy, r1[1]/sy, r1[2]/sy};
    float u2[3] = {r2[0]/sz, r2[1]/sz, r2[2]/sz};
    if (std::fabs(dot3(u0, u1)) > 0.12f || std::fabs(dot3(u0, u2)) > 0.12f || std::fabs(dot3(u1, u2)) > 0.12f) {
        return false;
    }
    float tmpInv[16];
    if (!invertMatrix4x4(mIn, tmpInv)) return false;

    setIdentity4x4(outMV);
    outMV[0] = u0[0]; outMV[4] = u0[1]; outMV[8]  = u0[2];
    outMV[1] = u1[0]; outMV[5] = u1[1]; outMV[9]  = u1[2];
    outMV[2] = u2[0]; outMV[6] = u2[1]; outMV[10] = u2[2];
    outMV[12] = mIn[12] / sx;
    outMV[13] = mIn[13] / sy;
    outMV[14] = mIn[14] / sz;
    if (!invertMatrix4x4(outMV, outMVInv)) return false;

    std::memset(outProj, 0, sizeof(float) * 16);
    outProj[0]  = sx;
    outProj[5]  = sy;
    outProj[10] = 2.0f * sz;
    outProj[14] = -1.0f;
    outProj[15] = 1.0f;
    return invertMatrix4x4(outProj, outProjInv);
}

static bool tryExtractVVDirectionalLightingPass(const uint8_t *raw,
                                                size_t byteLen,
                                                NSUInteger gbufW,
                                                NSUInteger gbufH,
                                                VVGlobalDirLightData &out) {
    if (!raw || byteLen < kDirLightMinBytes) return false;
    float shProj0[16] = {}, shInvProj0[16] = {}, shDir[4] = {};
    std::memcpy(shProj0,    raw + kDirLightOffCascadeShadowProj0,    64);
    std::memcpy(shInvProj0, raw + kDirLightOffCascadeShadowInvProj0, 64);
    std::memcpy(shDir,      raw + kDirLightOffShadowDir,             16);

    float shDirLenSq = shDir[0]*shDir[0] + shDir[1]*shDir[1] + shDir[2]*shDir[2];
    if (std::isfinite(shDirLenSq) && shDirLenSq > 0.01f && shDirLenSq < 100.0f) {
        float invL = 1.0f / std::sqrt(shDirLenSq);
        out.shadowDir[0] = shDir[0] * invL;
        out.shadowDir[1] = shDir[1] * invL;
        out.shadowDir[2] = shDir[2] * invL;
        out.hasShadowDir = true;
    }

    if (decomposeOrthoShadowVP(shProj0, out.shadowMV, out.shadowMVInv, out.shadowProj, out.shadowProjInv)) {
        out.hasShadow0 = true;
    } else {
        // Check direct finiteness of CascadesShadowProj[0] / InvProj[0] before rejecting.
        bool invFinite = true;
        for (int i = 0; i < 16; ++i) {
            if (!std::isfinite(shProj0[i]) || !std::isfinite(shInvProj0[i])) { invFinite = false; break; }
        }
        if (invFinite) {
            float err = 0.0f;
            for (int r = 0; r < 4; ++r) {
                for (int c = 0; c < 4; ++c) {
                    float acc = 0.0f;
                    for (int k = 0; k < 4; ++k) acc += shInvProj0[k * 4 + r] * shProj0[c * 4 + k];
                    err = std::max(err, std::fabs(acc - ((r == c) ? 1.0f : 0.0f)));
                }
            }
            if (std::isfinite(err) && err < 0.05f) {
                setIdentity4x4(out.shadowMV);
                setIdentity4x4(out.shadowMVInv);
                std::memcpy(out.shadowProj, shProj0, 64);
                std::memcpy(out.shadowProjInv, shInvProj0, 64);
                out.hasShadow0 = true;
            }
        }
    }

    // Optional camera & diffuse light fallback from DirectionalLightingPass _Global.
    if (byteLen >= kDirLightOffProj + 64) {
        float projRaw[16] = {}, viewRaw[16] = {}, lc[4] = {}, ld[4] = {};
        std::memcpy(projRaw, raw + kDirLightOffProj, 64);
        std::memcpy(viewRaw, raw + kDirLightOffView, 64);
        std::memcpy(lc,      raw + kDirLightOffDiffuse, 16);
        std::memcpy(ld,      raw + kDirLightOffLightWorldDir, 16);
        if (tryExtractVVGameplayProj(projRaw, gbufW, gbufH, out.proj, out.invProj, out.fovDeg, out.projNote)) {
            out.hasProj = true;
        }
        if (isValidColMajorView3x3(viewRaw, out.viewRows)) {
            std::memcpy(out.view, viewRaw, 64);
            out.hasView = true;
        }
        float dLenSq = ld[0]*ld[0] + ld[1]*ld[1] + ld[2]*ld[2];
        if (std::isfinite(lc[0]) && std::isfinite(lc[1]) && std::isfinite(lc[2]) &&
            std::isfinite(dLenSq) && dLenSq > 0.01f && dLenSq < 100.0f) {
            float invL = 1.0f / std::sqrt(dLenSq);
            out.lightColor[0] = lc[0]; out.lightColor[1] = lc[1]; out.lightColor[2] = lc[2]; out.lightColor[3] = lc[3];
            out.lightDir[0] = ld[0] * invL; out.lightDir[1] = ld[1] * invL; out.lightDir[2] = ld[2] * invL;
            out.hasLightDir = true;
        }
    }
    return out.hasShadow0 || out.hasShadowDir || out.hasProj;
}

static void inspectVVUniformBytes(bool isP06,
                                  bool isFragment,
                                  uint32_t slotIndex,
                                  const void *rawBytes,
                                  size_t byteLen,
                                  uint64_t offset,
                                  uint64_t totalLen) {
    if (!rawBytes || byteLen < 64) return;
    const uint8_t *rawU8 = static_cast<const uint8_t *>(rawBytes);
    const size_t availFloats = std::min<size_t>(byteLen / sizeof(float), 128);
    if (availFloats < 16) return;

    float f[128] = {};
    std::memcpy(f, rawBytes, availFloats * sizeof(float));

    NSUInteger curW = 0, curH = 0;
    {
        std::lock_guard<std::mutex> lock(vvLiveMutex());
        curW = vvLiveState().gbufW;
        curH = vvLiveState().gbufH;
    }
    if (isVVCubemapSize(curW, curH)) return;

    if (offset > 0 && slotIndex <= 2) {
        recordGeomBufOffset(isP06 ? (isFragment ? "P06_fb" : "P06_vb") : "DirL_fb",
                            slotIndex, offset, totalLen);
    }

    // 1. Primary verified _Global extraction on exact spec offsets (NO 512B truncation!).
    bool gotExactP06 = false;
    bool gotExactDirLight = false;
    VVGlobalP06Data p06Data{};
    VVGlobalDirLightData dlData{};
    if (isP06 && slotIndex == 0 && byteLen >= kP06GlobalMinBytes) {
        gotExactP06 = tryExtractVVGlobalP06(rawU8, byteLen, curW, curH, isFragment, p06Data);
        if (gotExactP06) {
            std::lock_guard<std::mutex> lock(vvLiveMutex());
            VVLiveState &vs = vvLiveState();
            if (p06Data.hasProj) {
                std::memcpy(vs.vvProj, p06Data.proj, 64);
                std::memcpy(vs.vvProjInv, p06Data.invProj, 64);
                vs.vvProjFovDeg = p06Data.fovDeg;
                vs.vvProjOffset = static_cast<uint32_t>(kP06OffProj);
                std::snprintf(vs.vvProjSrc, sizeof(vs.vvProjSrc), "%s", isFragment ? "P06_Frag" : "P06_Vert");
                vs.hasVVProj = true;
                vs.projLockedVerified = true;
            }
            if (p06Data.hasView) {
                std::memcpy(vs.vvFullView, p06Data.view, 64);
                std::memcpy(vs.vvView, p06Data.viewRows, sizeof(vs.vvView));
                std::snprintf(vs.vvMVSrc, sizeof(vs.vvMVSrc), "%s@0x250", isFragment ? "P06_Frag" : "P06_Vert");
                vs.hasVVView = true;
                vs.viewLockedVerified = true;
            }
            if (p06Data.hasViewProj) {
                std::memcpy(vs.vvViewProj, p06Data.viewProj, 64);
                vs.hasVVViewProj = true;
            }
            if (p06Data.hasPrevViewProj) {
                std::memcpy(vs.vvPrevViewProj, p06Data.prevViewProj, 64);
                vs.hasVVPrevViewProj = true;
            }
            if (p06Data.hasCamPos && !vs.hasVVCamPos) {
                std::memcpy(vs.vvCamPos, p06Data.camPos, sizeof(vs.vvCamPos));
                vs.hasVVCamPos = true;
            }
            if (p06Data.hasLight) {
                std::memcpy(vs.vvLightDir, p06Data.lightDir, sizeof(vs.vvLightDir));
                std::memcpy(vs.vvLightColor, p06Data.lightColor, sizeof(vs.vvLightColor));
                vs.hasVVLightDir = true;
            }
        }
    } else if (!isP06 && slotIndex == 0 && byteLen >= kDirLightMinBytes) {
        gotExactDirLight = tryExtractVVDirectionalLightingPass(rawU8, byteLen, curW, curH, dlData);
        if (gotExactDirLight) {
            std::lock_guard<std::mutex> lock(vvLiveMutex());
            VVLiveState &vs = vvLiveState();
            if (dlData.hasShadow0) {
                std::memcpy(vs.vvShadowMV, dlData.shadowMV, 64);
                std::memcpy(vs.vvShadowMVInv, dlData.shadowMVInv, 64);
                std::memcpy(vs.vvShadowProj, dlData.shadowProj, 64);
                std::memcpy(vs.vvShadowProjInv, dlData.shadowProjInv, 64);
                vs.vvShadowOffset = static_cast<uint32_t>(kDirLightOffCascadeShadowProj0);
                std::snprintf(vs.vvShadowSrc, sizeof(vs.vvShadowSrc), "DirLight");
                vs.hasVVShadowMat = true;
            }
            if (dlData.hasShadowDir) {
                std::memcpy(vs.vvShadowDir, dlData.shadowDir, sizeof(vs.vvShadowDir));
                vs.hasVVShadowDir = true;
            }
            if (dlData.hasLightDir && !vs.hasVVLightDir) {
                std::memcpy(vs.vvLightDir, dlData.lightDir, sizeof(vs.vvLightDir));
                std::memcpy(vs.vvLightColor, dlData.lightColor, sizeof(vs.vvLightColor));
                vs.hasVVLightDir = true;
            }
            // Only populate camera proj/view from DirLight if P06 didn't already lock verified offsets.
            if (dlData.hasProj && !vs.projLockedVerified) {
                std::memcpy(vs.vvProj, dlData.proj, 64);
                std::memcpy(vs.vvProjInv, dlData.invProj, 64);
                vs.vvProjFovDeg = dlData.fovDeg;
                vs.vvProjOffset = static_cast<uint32_t>(kDirLightOffProj);
                std::snprintf(vs.vvProjSrc, sizeof(vs.vvProjSrc), "DirLight");
                vs.hasVVProj = true;
                vs.projLockedVerified = true;
            }
            if (dlData.hasView && !vs.viewLockedVerified) {
                std::memcpy(vs.vvFullView, dlData.view, 64);
                std::memcpy(vs.vvView, dlData.viewRows, sizeof(vs.vvView));
                std::snprintf(vs.vvMVSrc, sizeof(vs.vvMVSrc), "DirLight@0x4d0");
                vs.hasVVView = true;
                vs.viewLockedVerified = true;
            }
        }
    }

    // 2. Legacy fallback scanner ONLY when exact _Global extractors did not lock.
    bool camMatched = false;
    bool gotShadowMat = gotExactDirLight && dlData.hasShadow0;
    size_t shadowOff = gotShadowMat ? kDirLightOffCascadeShadowProj0 : 0;
    float shMV[16] = {}, shMVInv[16] = {}, shProj[16] = {}, shProjInv[16] = {};
    if (!isP06 && slotIndex == 0 && availFloats >= 24) {
        if (curW >= 1024 && curH >= 512 &&
            std::fabs(f[20] - static_cast<float>(curW)) <= 2.0f &&
            std::fabs(f[21] - static_cast<float>(curH)) <= 2.0f) {
            if (std::isfinite(f[4]) && std::isfinite(f[5]) && std::isfinite(f[6])) {
                const float mag = std::fabs(f[4]) + std::fabs(f[5]) + std::fabs(f[6]);
                if (mag > 1e-4f && mag < 1e8f) {
                    std::lock_guard<std::mutex> lock(vvLiveMutex());
                    VVLiveState &vs = vvLiveState();
                    vs.vvCamPos[0] = -f[4];
                    vs.vvCamPos[1] = -f[5];
                    vs.vvCamPos[2] = -f[6];
                    vs.hasVVCamPos = true;
                    camMatched = true;
                }
            }
            if (!gotShadowMat) {
                gotShadowMat = tryExtractVVShadowCascade0(f, availFloats, shMV, shMVInv, shProj, shProjInv, shadowOff);
            }
        }
    }

    bool gotProj = gotExactP06 && p06Data.hasProj;
    bool gotView = gotExactP06 && p06Data.hasView;
    size_t projOff = gotProj ? kP06OffProj : 0;
    size_t viewOff = gotView ? kP06OffView : 0;
    float projOut[16] = {}, projInv[16] = {}, viewRows[9] = {};
    std::string projNote = gotProj ? p06Data.projNote : std::string();
    if (!gotExactP06 && !gotExactDirLight) {
        for (size_t base = 0; base + 16 <= availFloats; base += 4) {
            if (!gotProj && tryExtractVVPerspectiveProj(&f[base], curW, curH, projOut, projInv, projNote)) {
                // Enforce gameplay lock (proj[1][1] in (1.0, 2.0)) so 121 deg frustum never wins.
                if (projOut[5] > 1.0f && projOut[5] < 2.0f) {
                    gotProj = true;
                    projOff = base * sizeof(float);
                }
            }
            if (!gotView && tryExtractVVOrthonormalRot3x3(&f[base], viewRows)) {
                gotView = true;
                viewOff = base * sizeof(float);
            }
            if (gotProj && gotView) break;
        }
        if (gotProj || gotView || gotShadowMat) {
            std::lock_guard<std::mutex> lock(vvLiveMutex());
            VVLiveState &vs = vvLiveState();
            if (gotProj && !vs.projLockedVerified && !vs.hasVVProj) {
                std::memcpy(vs.vvProj, projOut, sizeof(projOut));
                std::memcpy(vs.vvProjInv, projInv, sizeof(projInv));
                vs.vvProjFovDeg = 2.0f * std::atan(1.0f / projOut[5]) * (180.0f / 3.14159265358979323846f);
                vs.vvProjOffset = static_cast<uint32_t>(projOff);
                std::snprintf(vs.vvProjSrc, sizeof(vs.vvProjSrc), "%s", isP06 ? "scan_P06" : "scan_DirL");
                vs.hasVVProj = true;
            }
            if (gotView && !vs.viewLockedVerified && !vs.hasVVView) {
                std::memcpy(vs.vvView, viewRows, sizeof(viewRows));
                std::snprintf(vs.vvMVSrc, sizeof(vs.vvMVSrc), "%s", isP06 ? "scan_P06" : "scan_DirL");
                vs.hasVVView = true;
            }
            if (gotShadowMat && !vs.hasVVShadowMat) {
                std::memcpy(vs.vvShadowMV, shMV, sizeof(shMV));
                std::memcpy(vs.vvShadowMVInv, shMVInv, sizeof(shMVInv));
                std::memcpy(vs.vvShadowProj, shProj, sizeof(shProj));
                std::memcpy(vs.vvShadowProjInv, shProjInv, sizeof(shProjInv));
                vs.vvShadowOffset = static_cast<uint32_t>(shadowOff * sizeof(float));
                std::snprintf(vs.vvShadowSrc, sizeof(vs.vvShadowSrc), "scan_P43");
                vs.hasVVShadowMat = true;
            }
        }
    }

    // 3. One-shot 128-float diagnostic dump (first active VV frame or manual Dump Frame).
    std::lock_guard<std::mutex> bLock(vvBufProbeMutex());
    VVBufferProbeDump &bd = vvBufProbeData();
    if (!bd.activeThisFrame) return;
    if (isP06 && !isFragment && slotIndex == 0 && !bd.hasP06V0) {
        bd.hasP06V0 = true;
        bd.p06V0Offset = offset;
        bd.p06V0Len = totalLen;
        bd.p06V0Count = availFloats;
        std::memcpy(bd.p06V0, f, availFloats * sizeof(float));
    } else if (isP06 && !isFragment && slotIndex == 1 && !bd.hasP06V1) {
        bd.hasP06V1 = true;
        bd.p06V1Offset = offset;
        bd.p06V1Len = totalLen;
        bd.p06V1Count = availFloats;
        std::memcpy(bd.p06V1, f, availFloats * sizeof(float));
    } else if (!isP06 && slotIndex == 0 && !bd.hasP43F0) {
        bd.hasP43F0 = true;
        bd.p43F0Offset = offset;
        bd.p43F0Len = totalLen;
        bd.p43F0Count = availFloats;
        std::memcpy(bd.p43F0, f, availFloats * sizeof(float));
    }
    const uint8_t slotBit = static_cast<uint8_t>(1u << ((isP06 ? (isFragment ? 2u : 0u) : 4u) + (slotIndex & 1u)));
    if ((bd.diagLoggedMask & slotBit) == 0) {
        bd.diagLoggedMask |= slotBit;
        char line[360];
        std::snprintf(line, sizeof(line), "  %s[%u] len=%zu off=%llu cam=%d exactP06=%d exactDirL=%d proj=%s view=%s sh0=%s shDir=%d\n",
                      isP06 ? (isFragment ? "P06_fb" : "P06_vb") : "DirL_fb",
                      slotIndex, byteLen, (unsigned long long)offset,
                      camMatched ? 1 : 0, gotExactP06 ? 1 : 0, gotExactDirLight ? 1 : 0,
                      gotProj ? (std::string("HIT@") + std::to_string(projOff) + "(" + projNote + ")").c_str() : "miss",
                      gotView ? (std::string("HIT@") + std::to_string(viewOff)).c_str() : "miss",
                      gotShadowMat ? (std::string("HIT@") + std::to_string(shadowOff)).c_str() : "miss",
                      (gotExactDirLight && dlData.hasShadowDir) ? 1 : 0);
        if (bd.diagNotes.size() < 2048) bd.diagNotes += line;
    }
}

static void inspectVVUniformBuffer(bool isP06, bool isFragment, uint32_t slotIndex, id<MTLBuffer> buffer, NSUInteger offset) {
    if (!buffer || buffer.storageMode == MTLStorageModePrivate || !buffer.contents) return;
    if (buffer.length <= offset || (buffer.length - offset) < 64) return;
    const uint8_t *src = static_cast<const uint8_t *>(buffer.contents) + offset;
    inspectVVUniformBytes(isP06, isFragment, slotIndex, src, buffer.length - offset,
                          static_cast<uint64_t>(offset), static_cast<uint64_t>(buffer.length));
}

static void flushVVBufferProbeAsync(VVBufferProbeDump &&dump) {
    if (!g_ioQueue) return;
    auto *heapDump = new VVBufferProbeDump(std::move(dump));
    dispatch_async(g_ioQueue, ^{
        @autoreleasepool {
            std::unique_ptr<VVBufferProbeDump> ptr(heapDump);
            if (!ptr->hasP06V0 && !ptr->hasP06V1 && !ptr->hasP43F0 && ptr->diagNotes.empty()) return;
            NSMutableString *out = [NSMutableString stringWithFormat:@"\n[%@] [VV_BUF_PROBE]\n", [NSDate date]];
            if (!ptr->diagNotes.empty()) {
                [out appendFormat:@"MatrixMatch:\n%s", ptr->diagNotes.c_str()];
            }
            auto appendBuf = [&](NSString *title, bool present, uint64_t off, uint64_t len, size_t cnt, const float *arr) {
                if (!present) {
                    [out appendFormat:@"%@: not captured\n", title];
                    return;
                }
                [out appendFormat:@"%@ (offset=%llu len=%llu floats=%zu):\n",
                                  title, (unsigned long long)off, (unsigned long long)len, cnt];
                for (size_t i = 0; i < cnt; i += 8) {
                    NSMutableString *row = [NSMutableString stringWithFormat:@"  [%03zu..%03zu]", i, std::min(i + 7, cnt - 1)];
                    for (size_t j = i; j < std::min(i + 8, cnt); ++j) {
                        if (std::isfinite(arr[j])) [row appendFormat:@" %.4f", arr[j]];
                        else [row appendString:@" NaN/Inf"];
                    }
                    [out appendFormat:@"%@\n", row];
                }
            };
            appendBuf(@"P06_VertexBuf0", ptr->hasP06V0, ptr->p06V0Offset, ptr->p06V0Len, ptr->p06V0Count, ptr->p06V0);
            appendBuf(@"P06_VertexBuf1", ptr->hasP06V1, ptr->p06V1Offset, ptr->p06V1Len, ptr->p06V1Count, ptr->p06V1);
            appendBuf(@"P43_FragBuf0",   ptr->hasP43F0, ptr->p43F0Offset, ptr->p43F0Len, ptr->p43F0Count, ptr->p43F0);
            MRTXSessionLogAppend(out);
        }
    });
}

void mrx_setVertexBuffer(id self, SEL _cmd, id<MTLBuffer> buffer, NSUInteger offset, NSUInteger index) {
    if (g_planBInDrawHook) {
        IMP orig = getOrigImp(self, _cmd);
        if (orig) reinterpret_cast<void (*)(id, SEL, id<MTLBuffer>, NSUInteger, NSUInteger)>(orig)(self, _cmd, buffer, offset, index);
        return;
    }
    planBRecordVertexBuffer(self, buffer, offset, index);
    uintptr_t encPtr = reinterpret_cast<uintptr_t>((__bridge void *)self);
    if (index <= 3 && vvP06EncoderPtr().load(std::memory_order_relaxed) == encPtr) {
        {
            std::lock_guard<std::mutex> lock(vvLiveMutex());
            vvLiveState().p06VertexBufs[index] = buffer;
        }
        inspectVVUniformBuffer(true, false, static_cast<uint32_t>(index), buffer, offset);
    }
    trackBufferSlot(self, true, buffer, offset, index, false, 0);
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, id<MTLBuffer>, NSUInteger, NSUInteger)>(orig)(self, _cmd, buffer, offset, index);
}

void mrx_setVertexBuffersRange(id self, SEL _cmd, const id<MTLBuffer> __unsafe_unretained *buffers, const NSUInteger *offsets, NSRange range) {
    if (g_planBInDrawHook) {
        IMP orig = getOrigImp(self, _cmd);
        if (orig) reinterpret_cast<void (*)(id, SEL, const id<MTLBuffer> __unsafe_unretained *, const NSUInteger *, NSRange)>(orig)(self, _cmd, buffers, offsets, range);
        return;
    }
    uintptr_t encPtr = reinterpret_cast<uintptr_t>((__bridge void *)self);
    if (buffers && offsets) {
        for (NSUInteger i = 0; i < range.length; ++i) {
            planBRecordVertexBuffer(self, buffers[i], offsets[i], range.location + i);
        }
    }
    if (buffers && offsets && vvP06EncoderPtr().load(std::memory_order_relaxed) == encPtr) {
        for (NSUInteger i = 0; i < range.length; ++i) {
            NSUInteger slot = range.location + i;
            if (slot <= 3) {
                {
                    std::lock_guard<std::mutex> lock(vvLiveMutex());
                    vvLiveState().p06VertexBufs[slot] = buffers[i];
                }
                inspectVVUniformBuffer(true, false, static_cast<uint32_t>(slot), buffers[i], offsets[i]);
            }
        }
    }
    if (isCapturingFrame().load(std::memory_order_acquire) && buffers && offsets) {
        for (NSUInteger i = 0; i < range.length; ++i) trackBufferSlot(self, true, buffers[i], offsets[i], range.location + i, false, 0);
    }
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, const id<MTLBuffer> __unsafe_unretained *, const NSUInteger *, NSRange)>(orig)(self, _cmd, buffers, offsets, range);
}

void mrx_setVertexBufferOffset(id self, SEL _cmd, NSUInteger offset, NSUInteger index) {
    if (g_planBInDrawHook) {
        IMP orig = getOrigImp(self, _cmd);
        if (orig) reinterpret_cast<void (*)(id, SEL, NSUInteger, NSUInteger)>(orig)(self, _cmd, offset, index);
        return;
    }
    planBRecordVertexBufferOffset(self, offset, index);
    uintptr_t encPtr = reinterpret_cast<uintptr_t>((__bridge void *)self);
    if (index <= 3 && vvP06EncoderPtr().load(std::memory_order_relaxed) == encPtr) {
        id<MTLBuffer> cached = nil;
        {
            std::lock_guard<std::mutex> lock(vvLiveMutex());
            cached = vvLiveState().p06VertexBufs[index];
        }
        recordGeomBufOffset("P06_vbOff", static_cast<uint32_t>(index), static_cast<uint64_t>(offset), cached ? static_cast<uint64_t>(cached.length) : 0);
        if (cached) inspectVVUniformBuffer(true, false, static_cast<uint32_t>(index), cached, offset);
    }
    if (isCapturingFrame().load(std::memory_order_acquire) && index < kMaxTrackedSlots) {
        std::lock_guard<std::mutex> lock(captureMutex());
        auto it = activeEncoders().find(encPtr);
        if (it != activeEncoders().end() && it->second.vertexBuffers[index].bound) {
            it->second.vertexBuffers[index].offset = static_cast<uint64_t>(offset);
        }
    }
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, NSUInteger, NSUInteger)>(orig)(self, _cmd, offset, index);
}

void mrx_setVertexBytes(id self, SEL _cmd, const void *bytes, NSUInteger length, NSUInteger index) {
    if (bytes && index <= 3 && vvP06EncoderPtr().load(std::memory_order_relaxed) == reinterpret_cast<uintptr_t>((__bridge void *)self)) {
        inspectVVUniformBytes(true, false, static_cast<uint32_t>(index), bytes, static_cast<size_t>(length), 0, static_cast<uint64_t>(length));
    }
    trackBufferSlot(self, true, nil, 0, index, true, length, bytes);
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, const void *, NSUInteger, NSUInteger)>(orig)(self, _cmd, bytes, length, index);
}

void mrx_setFragmentBuffer(id self, SEL _cmd, id<MTLBuffer> buffer, NSUInteger offset, NSUInteger index) {
    if (g_planBInDrawHook) {
        IMP orig = getOrigImp(self, _cmd);
        if (orig) reinterpret_cast<void (*)(id, SEL, id<MTLBuffer>, NSUInteger, NSUInteger)>(orig)(self, _cmd, buffer, offset, index);
        return;
    }
    planBRecordFragmentBuffer(self, buffer, offset, index);
    uintptr_t encPtr = reinterpret_cast<uintptr_t>((__bridge void *)self);
    if (index <= 3 && vvP06EncoderPtr().load(std::memory_order_relaxed) == encPtr) {
        {
            std::lock_guard<std::mutex> lock(vvLiveMutex());
            vvLiveState().p06FragBufs[index] = buffer;
        }
        inspectVVUniformBuffer(true, true, static_cast<uint32_t>(index), buffer, offset);
    }
    if (index <= 3 && vvP38EncoderPtr().load(std::memory_order_relaxed) == encPtr) {
        {
            std::lock_guard<std::mutex> lock(vvLiveMutex());
            vvLiveState().p38FragBufs[index] = buffer;
        }
        inspectVVUniformBuffer(false, true, static_cast<uint32_t>(index), buffer, offset);
        if (index == 0 && vvProbeRecording().load(std::memory_order_relaxed) && buffer &&
            buffer.storageMode != MTLStorageModePrivate && buffer.contents &&
            buffer.length >= offset + 256) {
            std::lock_guard<std::mutex> lock(vvProbeMutex());
            auto data = vvProbeCurrentData();
            if (data && !data->hasP38FragBuf0) {
                const uint8_t *src = static_cast<const uint8_t *>(buffer.contents) + offset;
                std::memcpy(data->p38FragBuf0, src, sizeof(data->p38FragBuf0));
                data->p38BufOffset = static_cast<uint64_t>(offset);
                data->p38BufLength = static_cast<uint64_t>(buffer.length);
                data->hasP38FragBuf0 = true;
            }
        }
    }
    trackBufferSlot(self, false, buffer, offset, index, false, 0);
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, id<MTLBuffer>, NSUInteger, NSUInteger)>(orig)(self, _cmd, buffer, offset, index);
}

void mrx_setFragmentBuffersRange(id self, SEL _cmd, const id<MTLBuffer> __unsafe_unretained *buffers, const NSUInteger *offsets, NSRange range) {
    uintptr_t encPtr = reinterpret_cast<uintptr_t>((__bridge void *)self);
    if (buffers && offsets) {
        for (NSUInteger i = 0; i < range.length; ++i) {
            planBRecordFragmentBuffer(self, buffers[i], offsets[i], range.location + i);
        }
    }
    if (buffers && offsets && vvP06EncoderPtr().load(std::memory_order_relaxed) == encPtr) {
        for (NSUInteger i = 0; i < range.length; ++i) {
            NSUInteger slot = range.location + i;
            if (slot <= 3) {
                {
                    std::lock_guard<std::mutex> lock(vvLiveMutex());
                    vvLiveState().p06FragBufs[slot] = buffers[i];
                }
                inspectVVUniformBuffer(true, true, static_cast<uint32_t>(slot), buffers[i], offsets[i]);
            }
        }
    }
    if (buffers && offsets && vvP38EncoderPtr().load(std::memory_order_relaxed) == encPtr) {
        for (NSUInteger i = 0; i < range.length; ++i) {
            NSUInteger slot = range.location + i;
            if (slot <= 3) {
                {
                    std::lock_guard<std::mutex> lock(vvLiveMutex());
                    vvLiveState().p38FragBufs[slot] = buffers[i];
                }
                inspectVVUniformBuffer(false, true, static_cast<uint32_t>(slot), buffers[i], offsets[i]);
            }
        }
        if (vvProbeRecording().load(std::memory_order_relaxed) && range.location == 0 && range.length > 0) {
            id<MTLBuffer> b0 = buffers[0];
            NSUInteger o0 = offsets[0];
            if (b0 && b0.storageMode != MTLStorageModePrivate && b0.contents && b0.length >= o0 + 256) {
                std::lock_guard<std::mutex> lock(vvProbeMutex());
                auto data = vvProbeCurrentData();
                if (data && !data->hasP38FragBuf0) {
                    const uint8_t *src = static_cast<const uint8_t *>(b0.contents) + o0;
                    std::memcpy(data->p38FragBuf0, src, sizeof(data->p38FragBuf0));
                    data->p38BufOffset = static_cast<uint64_t>(o0);
                    data->p38BufLength = static_cast<uint64_t>(b0.length);
                    data->hasP38FragBuf0 = true;
                }
            }
        }
    }
    if (isCapturingFrame().load(std::memory_order_acquire) && buffers && offsets) {
        for (NSUInteger i = 0; i < range.length; ++i) trackBufferSlot(self, false, buffers[i], offsets[i], range.location + i, false, 0);
    }
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, const id<MTLBuffer> __unsafe_unretained *, const NSUInteger *, NSRange)>(orig)(self, _cmd, buffers, offsets, range);
}

void mrx_setFragmentBufferOffset(id self, SEL _cmd, NSUInteger offset, NSUInteger index) {
    planBRecordFragmentBufferOffset(self, offset, index);
    uintptr_t encPtr = reinterpret_cast<uintptr_t>((__bridge void *)self);
    if (index <= 3 && vvP06EncoderPtr().load(std::memory_order_relaxed) == encPtr) {
        id<MTLBuffer> cached = nil;
        {
            std::lock_guard<std::mutex> lock(vvLiveMutex());
            cached = vvLiveState().p06FragBufs[index];
        }
        recordGeomBufOffset("P06_fbOff", static_cast<uint32_t>(index), static_cast<uint64_t>(offset), cached ? static_cast<uint64_t>(cached.length) : 0);
        if (cached) inspectVVUniformBuffer(true, true, static_cast<uint32_t>(index), cached, offset);
    }
    if (index <= 3 && vvP38EncoderPtr().load(std::memory_order_relaxed) == encPtr) {
        id<MTLBuffer> cached = nil;
        {
            std::lock_guard<std::mutex> lock(vvLiveMutex());
            cached = vvLiveState().p38FragBufs[index];
        }
        recordGeomBufOffset("DirL_fbOff", static_cast<uint32_t>(index), static_cast<uint64_t>(offset), cached ? static_cast<uint64_t>(cached.length) : 0);
        if (cached) inspectVVUniformBuffer(false, true, static_cast<uint32_t>(index), cached, offset);
    }
    if (isCapturingFrame().load(std::memory_order_acquire) && index < kMaxTrackedSlots) {
        std::lock_guard<std::mutex> lock(captureMutex());
        auto it = activeEncoders().find(encPtr);
        if (it != activeEncoders().end() && it->second.fragmentBuffers[index].bound) {
            it->second.fragmentBuffers[index].offset = static_cast<uint64_t>(offset);
        }
    }
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, NSUInteger, NSUInteger)>(orig)(self, _cmd, offset, index);
}

void mrx_setFragmentBytes(id self, SEL _cmd, const void *bytes, NSUInteger length, NSUInteger index) {
    if (g_planBInDrawHook) {
        IMP orig = getOrigImp(self, _cmd);
        if (orig) reinterpret_cast<void (*)(id, SEL, const void *, NSUInteger, NSUInteger)>(orig)(self, _cmd, bytes, length, index);
        return;
    }
    planBRecordFragmentBytes(self, bytes, length, index);
    uintptr_t encPtr = reinterpret_cast<uintptr_t>((__bridge void *)self);
    if (bytes && index <= 3 && vvP06EncoderPtr().load(std::memory_order_relaxed) == encPtr) {
        inspectVVUniformBytes(true, true, static_cast<uint32_t>(index), bytes, static_cast<size_t>(length), 0, static_cast<uint64_t>(length));
    }
    if (bytes && index <= 3 && vvP38EncoderPtr().load(std::memory_order_relaxed) == encPtr) {
        inspectVVUniformBytes(false, true, static_cast<uint32_t>(index), bytes, static_cast<size_t>(length), 0, static_cast<uint64_t>(length));
    }
    trackBufferSlot(self, false, nil, 0, index, true, length, bytes);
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
    }
    std::lock_guard<std::mutex> lock(captureMutex());
    auto it = activeEncoders().find(reinterpret_cast<uintptr_t>((__bridge void *)self));
    if (it != activeEncoders().end()) it->second.fragmentTextures[index] = std::move(snap);
}

static inline bool isExactVVGbuf2D(id<MTLTexture> tex,
                                    NSUInteger expectedW,
                                    NSUInteger expectedH,
                                    MTLPixelFormat expectedFmt) {
    return (tex &&
            tex.textureType == MTLTextureType2D &&
            tex.pixelFormat == expectedFmt &&
            expectedW >= 1024 && expectedH >= 512 &&
            tex.width == expectedW &&
            tex.height == expectedH);
}

static void ensureVVShadowSlice0View(id<MTLTexture> arrayTex) {
    if (!arrayTex || !g_res) return;
    if (arrayTex.textureType != MTLTextureType2DArray ||
        arrayTex.pixelFormat != MTLPixelFormatDepth32Float ||
        arrayTex.width != 2048 || arrayTex.height != 2048) {
        return;
    }
    uintptr_t srcPtr = reinterpret_cast<uintptr_t>((__bridge const void *)arrayTex);
    if (g_res.vvShadowArraySourcePtr == srcPtr && g_res.vvShadowSlice0View) return;

    if ((arrayTex.usage & MTLTextureUsageShaderRead) == 0) {
        if (!g_vvShadowViewFailLogged) {
            g_vvShadowViewFailLogged = true;
            MRTXSessionLogAppend(@"[VV_SHADOW] cascade array missing MTLTextureUsageShaderRead; cannot create slice-0 view.");
        }
        return;
    }
    id<MTLTexture> v0 = [arrayTex newTextureViewWithPixelFormat:MTLPixelFormatDepth32Float
                                                   textureType:MTLTextureType2D
                                                        levels:NSMakeRange(0, 1)
                                                        slices:NSMakeRange(0, 1)];
    if (v0) {
        v0.label = @"MRTX_VVShadowCascade0_2DView";
        g_res.vvShadowSlice0View = v0;
        g_res.vvShadowArraySourcePtr = srcPtr;
    } else if (!g_vvShadowViewFailLogged) {
        g_vvShadowViewFailLogged = true;
        MRTXSessionLogAppend(@"[VV_SHADOW] newTextureViewWithPixelFormat returned nil for 2048x2048 Depth32Float 2DArray.");
    }
}

static void ensureVVShadowR32Copy(id<MTLCommandBuffer> cmdBuf) {
    MRTXRenderResources *res = g_res;
    if (!cmdBuf || !res || !res.vvShadowSlice0View || !res.depthCopyPSO) return;
    if ((res.vvShadowSlice0View.usage & MTLTextureUsageShaderRead) == 0) return;
    if (!res.vvShadowR32Tex ||
        res.vvShadowR32Tex.width != res.vvShadowSlice0View.width ||
        res.vvShadowR32Tex.height != res.vvShadowSlice0View.height) {
        res.vvShadowR32Tex = makePrivateTexture(cmdBuf.device,
                                                res.vvShadowSlice0View.width,
                                                res.vvShadowSlice0View.height,
                                                MTLPixelFormatR32Float,
                                                MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead,
                                                @"MRTX_VVShadowCascade0_R32F");
    }
    if (res.vvShadowR32Tex) {
        metalrtx::PostProcessUniforms dummy{};
        encodeFullscreenPass(cmdBuf, res.vvShadowR32Tex, res.depthCopyPSO,
                             res.vvShadowSlice0View, nil, nil,
                             res.linearSampler, res.nearestSampler, dummy, @"MRTX_VVShadowToR32F");
    }
}

static void vvInspectFragmentTexture(id self, id<MTLTexture> texture, NSUInteger index) {
    if (!texture) return;
    const bool lightingOn = vvLightingActive().load(std::memory_order_relaxed);
    const bool isP38Enc = (vvP38EncoderPtr().load(std::memory_order_relaxed) == reinterpret_cast<uintptr_t>((__bridge void *)self));
    if (!lightingOn && !isP38Enc) return;

    // 1. Capture the FIRST 2048x2048 Depth32Float 2DArray shadow cascade seen after shadow passes (P47 fragTex[8]).
    if (lightingOn &&
        texture.textureType == MTLTextureType2DArray &&
        texture.pixelFormat == MTLPixelFormatDepth32Float &&
        texture.width == 2048 && texture.height == 2048) {
        bool shouldCapture = false;
        {
            std::lock_guard<std::mutex> lock(vvLiveMutex());
            VVLiveState &vs = vvLiveState();
            if (vs.activeThisFrame && vs.seenShadowThisFrame && !vs.shadow0CapturedThisFrame) {
                vs.shadow0CapturedThisFrame = true;
                vs.shadowArrayRaw = texture;
                shouldCapture = true;
            }
        }
        if (shouldCapture) {
            ensureVVShadowSlice0View(texture);
        }
    }

    // 2. Never overwrite full-res G-buffer C0/C1/C2 unless the bound texture is 2D,
    //    matches the exact P06-P11 G-buffer dimensions (>= 1024), and exact pixel format.
    if (isP38Enc && texture.textureType == MTLTextureType2D) {
        std::lock_guard<std::mutex> lock(vvLiveMutex());
        VVLiveState &vs = vvLiveState();
        if (index == 1 && isExactVVGbuf2D(texture, vs.gbufW, vs.gbufH, MTLPixelFormatRGBA8Unorm)) {
            vs.c1 = texture;
            if (g_res) g_res.vvGbufC1 = texture;
        } else if (index == 2 && isExactVVGbuf2D(texture, vs.gbufW, vs.gbufH, MTLPixelFormatRGBA16Uint)) {
            vs.c0 = texture;
            if (g_res) g_res.vvGbufC0 = texture;
        } else if (index == 3 && isExactVVGbuf2D(texture, vs.gbufW, vs.gbufH, MTLPixelFormatRGBA16Float)) {
            vs.c2 = texture;
            if (g_res) g_res.vvGbufC2 = texture;
        }
    }
}

void mrx_setFragmentTexture(id self, SEL _cmd, id<MTLTexture> texture, NSUInteger index) {
    if (g_planBInDrawHook) {
        IMP orig = getOrigImp(self, _cmd);
        if (orig) reinterpret_cast<void (*)(id, SEL, id<MTLTexture>, NSUInteger)>(orig)(self, _cmd, texture, index);
        return;
    }
    planBRecordFragmentTexture(self, texture, index);
    vvInspectFragmentTexture(self, texture, index);
    trackFragmentTexture(self, texture, index);
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, id<MTLTexture>, NSUInteger)>(orig)(self, _cmd, texture, index);
}

void mrx_setFragmentTexturesRange(id self, SEL _cmd, const id<MTLTexture> __strong *textures, NSRange range) {
    if (g_planBInDrawHook) {
        IMP orig = getOrigImp(self, _cmd);
        if (orig) reinterpret_cast<void (*)(id, SEL, const id<MTLTexture> __strong *, NSRange)>(orig)(self, _cmd, textures, range);
        return;
    }
    if (textures) {
        for (NSUInteger i = 0; i < range.length; ++i) {
            planBRecordFragmentTexture(self, textures[i], range.location + i);
        }
    }
    if (textures && (vvLightingActive().load(std::memory_order_relaxed) ||
                     vvP38EncoderPtr().load(std::memory_order_relaxed) == reinterpret_cast<uintptr_t>((__bridge void *)self))) {
        for (NSUInteger i = 0; i < range.length; ++i) {
            vvInspectFragmentTexture(self, textures[i], range.location + i);
        }
    }
    if (isCapturingFrame().load(std::memory_order_acquire) && textures) {
        for (NSUInteger i = 0; i < range.length; ++i) trackFragmentTexture(self, textures[i], range.location + i);
    }
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, const id<MTLTexture> __strong *, NSRange)>(orig)(self, _cmd, textures, range);
}

static inline void vvP71RecordDraw(id enc) {
    if (!vvP71Armed().load(std::memory_order_relaxed)) return;
    std::lock_guard<std::mutex> lock(vvP71Mutex());
    auto &map = vvP71EncMap();
    auto it = map.find(reinterpret_cast<uintptr_t>((__bridge void *)enc));
    if (it != map.end()) {
        it->second.drawCount++;
    }
}

static inline bool vvShouldSkipDraw(id enc) {
    if (!vvSkipArmed().load(std::memory_order_relaxed)) return false;
    bool skip = false;
    {
        std::lock_guard<std::mutex> lock(vvSkipMutex());
        skip = (vvSkippedDrawEncs().find(reinterpret_cast<uintptr_t>((__bridge void *)enc)) != vvSkippedDrawEncs().end());
    }
    if (skip) {
        std::lock_guard<std::mutex> vLock(vvLiveMutex());
        vvLiveState().vvSkippedDraws++;
    }
    return skip;
}

static void vvMaybeRunOnP71End(id enc);

void mrx_drawPrimitives(id self, SEL _cmd, MTLPrimitiveType t, NSUInteger vs, NSUInteger vc) {
    if (g_planBInDrawHook) {
        IMP orig = getOrigImp(self, _cmd);
        if (orig) reinterpret_cast<void (*)(id, SEL, MTLPrimitiveType, NSUInteger, NSUInteger)>(orig)(self, _cmd, t, vs, vc);
        return;
    }
    recordPassGraphDraw(self);
    vvProbeRecordDraw(self);
    vvP71RecordDraw(self);
    if (isCapturingFrame().load(std::memory_order_acquire)) {
        std::lock_guard<std::mutex> lock(captureMutex());
        recordDrawLocked(self, false, static_cast<NSUInteger>(t), vc, 0, 1, static_cast<int64_t>(vs), 0);
    }
    if (vvShouldSkipDraw(self)) return;
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, MTLPrimitiveType, NSUInteger, NSUInteger)>(orig)(self, _cmd, t, vs, vc);
}

void mrx_drawPrimitivesInst(id self, SEL _cmd, MTLPrimitiveType t, NSUInteger vs, NSUInteger vc, NSUInteger ic) {
    recordPassGraphDraw(self);
    vvProbeRecordDraw(self);
    vvP71RecordDraw(self);
    if (isCapturingFrame().load(std::memory_order_acquire)) {
        std::lock_guard<std::mutex> lock(captureMutex());
        recordDrawLocked(self, false, static_cast<NSUInteger>(t), vc, 0, ic, static_cast<int64_t>(vs), 0);
    }
    if (vvShouldSkipDraw(self)) return;
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, MTLPrimitiveType, NSUInteger, NSUInteger, NSUInteger)>(orig)(self, _cmd, t, vs, vc, ic);
}

void mrx_drawPrimitivesInstBase(id self, SEL _cmd, MTLPrimitiveType t, NSUInteger vs, NSUInteger vc, NSUInteger ic, NSUInteger bi) {
    recordPassGraphDraw(self);
    vvProbeRecordDraw(self);
    vvP71RecordDraw(self);
    if (isCapturingFrame().load(std::memory_order_acquire)) {
        std::lock_guard<std::mutex> lock(captureMutex());
        recordDrawLocked(self, false, static_cast<NSUInteger>(t), vc, 0, ic, static_cast<int64_t>(vs), bi);
    }
    if (vvShouldSkipDraw(self)) return;
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, MTLPrimitiveType, NSUInteger, NSUInteger, NSUInteger, NSUInteger)>(orig)(self, _cmd, t, vs, vc, ic, bi);
}

void mrx_drawIndexed(id self, SEL _cmd, MTLPrimitiveType t, NSUInteger count, MTLIndexType it, id<MTLBuffer> ib, NSUInteger off) {
    if (g_planBInDrawHook) {
        IMP orig = getOrigImp(self, _cmd);
        if (orig) reinterpret_cast<void (*)(id, SEL, MTLPrimitiveType, NSUInteger, MTLIndexType, id<MTLBuffer>, NSUInteger)>(orig)(self, _cmd, t, count, it, ib, off);
        return;
    }
    recordPassGraphDraw(self);
    vvProbeRecordDraw(self);
    vvP71RecordDraw(self);
    if (isCapturingFrame().load(std::memory_order_acquire)) {
        std::lock_guard<std::mutex> lock(captureMutex());
        recordDrawLocked(self, true, static_cast<NSUInteger>(t), count, static_cast<NSUInteger>(it), 1, 0, 0);
    }
    if (vvShouldSkipDraw(self)) return;
    IMP orig = getOrigImp(self, _cmd);
    if (!orig) return;
    if (planBMaybeHookIndexedDraw(self, _cmd, t, count, it, ib, off,
                                  PlanBIndexedDrawKind::kPlain, 1, 0, 0, orig)) return;
    reinterpret_cast<void (*)(id, SEL, MTLPrimitiveType, NSUInteger, MTLIndexType, id<MTLBuffer>, NSUInteger)>(orig)(self, _cmd, t, count, it, ib, off);
}

void mrx_drawIndexedInst(id self, SEL _cmd, MTLPrimitiveType t, NSUInteger count, MTLIndexType it, id<MTLBuffer> ib, NSUInteger off, NSUInteger ic) {
    if (g_planBInDrawHook) {
        IMP orig = getOrigImp(self, _cmd);
        if (orig) reinterpret_cast<void (*)(id, SEL, MTLPrimitiveType, NSUInteger, MTLIndexType, id<MTLBuffer>, NSUInteger, NSUInteger)>(orig)(self, _cmd, t, count, it, ib, off, ic);
        return;
    }
    recordPassGraphDraw(self);
    vvProbeRecordDraw(self);
    vvP71RecordDraw(self);
    if (isCapturingFrame().load(std::memory_order_acquire)) {
        std::lock_guard<std::mutex> lock(captureMutex());
        recordDrawLocked(self, true, static_cast<NSUInteger>(t), count, static_cast<NSUInteger>(it), ic, 0, 0);
    }
    if (vvShouldSkipDraw(self)) return;
    IMP orig = getOrigImp(self, _cmd);
    if (!orig) return;
    if (planBMaybeHookIndexedDraw(self, _cmd, t, count, it, ib, off,
                                  PlanBIndexedDrawKind::kInst, ic, 0, 0, orig)) return;
    reinterpret_cast<void (*)(id, SEL, MTLPrimitiveType, NSUInteger, MTLIndexType, id<MTLBuffer>, NSUInteger, NSUInteger)>(orig)(self, _cmd, t, count, it, ib, off, ic);
}

void mrx_drawIndexedInstBase(id self, SEL _cmd, MTLPrimitiveType t, NSUInteger count, MTLIndexType it, id<MTLBuffer> ib, NSUInteger off, NSUInteger ic, NSInteger bv, NSUInteger bi) {
    if (g_planBInDrawHook) {
        IMP orig = getOrigImp(self, _cmd);
        if (orig) reinterpret_cast<void (*)(id, SEL, MTLPrimitiveType, NSUInteger, MTLIndexType, id<MTLBuffer>, NSUInteger, NSUInteger, NSInteger, NSUInteger)>(orig)(self, _cmd, t, count, it, ib, off, ic, bv, bi);
        return;
    }
    recordPassGraphDraw(self);
    vvProbeRecordDraw(self);
    vvP71RecordDraw(self);
    if (isCapturingFrame().load(std::memory_order_acquire)) {
        std::lock_guard<std::mutex> lock(captureMutex());
        recordDrawLocked(self, true, static_cast<NSUInteger>(t), count, static_cast<NSUInteger>(it), ic, static_cast<int64_t>(bv), bi);
    }
    if (vvShouldSkipDraw(self)) return;
    IMP orig = getOrigImp(self, _cmd);
    if (!orig) return;
    if (planBMaybeHookIndexedDraw(self, _cmd, t, count, it, ib, off,
                                  PlanBIndexedDrawKind::kInstBase, ic, bv, bi, orig)) return;
    reinterpret_cast<void (*)(id, SEL, MTLPrimitiveType, NSUInteger, MTLIndexType, id<MTLBuffer>, NSUInteger, NSUInteger, NSInteger, NSUInteger)>(orig)(self, _cmd, t, count, it, ib, off, ic, bv, bi);
}

void mrx_endEncoding(id self, SEL _cmd) {
    planBClearEncoder(self);
    {
        uintptr_t p = reinterpret_cast<uintptr_t>((__bridge void *)self);
        uintptr_t expP06 = p;
        vvP06EncoderPtr().compare_exchange_strong(expP06, 0, std::memory_order_release);
        uintptr_t expected = p;
        vvP38EncoderPtr().compare_exchange_strong(expected, 0, std::memory_order_release);
        if (vvSkipArmed().load(std::memory_order_relaxed)) {
            std::lock_guard<std::mutex> sLock(vvSkipMutex());
            vvSkippedDrawEncs().erase(p);
            if (vvSkippedDrawEncs().empty()) vvSkipArmed().store(false, std::memory_order_release);
        }
    }
    closePassGraphEncoder(self);
    if (hasScaledEncoders().load(std::memory_order_acquire)) {
        std::lock_guard<std::mutex> lock(renderMutex());
        auto &map = redirectedEncoders();
        map.erase(reinterpret_cast<uintptr_t>((__bridge void *)self));
        if (map.empty()) hasScaledEncoders().store(false, std::memory_order_release);
    }
    if (isCapturingFrame().load(std::memory_order_acquire)) {
        std::lock_guard<std::mutex> lock(captureMutex());
        auto &encs = activeEncoders();
        auto it = encs.find(reinterpret_cast<uintptr_t>((__bridge void *)self));
        if (it != encs.end()) {
            size_t idx = it->second.passVectorIndex;
            FrameDump &cur = currentFrame();
            if (idx < cur.passes.size() && cur.passes[idx].encoderLabel.empty()) {
                NSString *lbl = [(id<MTLRenderCommandEncoder>)self label];
                if (lbl) cur.passes[idx].encoderLabel = fromNSString(lbl);
            }
            encs.erase(it);
        }
        if ((g_finalizeOnNextEmptyEncoders && encs.empty()) ||
            (currentFrame().passes.size() >= kMaxPassesPerFrame && encs.empty())) {
            finalizeCaptureLocked(g_finalizeOnNextEmptyEncoders);
        }
    }
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL)>(orig)(self, _cmd);
    // Run read-only 1-frame [VV_GBUF_PROBE] blit copy AFTER the render encoder ends.
    vvProbeOnEndEncoding(self);
    // Execute MetalRTX bridge + pack graph (or VV Debug View) right after VV P79/P71 blit and before UI.
    vvMaybeRunOnP71End(self);
}

// ---------------------------------------------------------------------------
// Swizzled CommandBuffer Implementations (Frame Interception + Logger)
// ---------------------------------------------------------------------------

bool isDrawableColorTarget(id<MTLTexture> tex) {
    if (!tex) return false;
    uintptr_t known = lastDrawableTexPtr().load(std::memory_order_relaxed);
    if (known != 0 && reinterpret_cast<uintptr_t>((__bridge const void *)tex) == known) {
        return true;
    }
    double dw = drawableWidth().load(std::memory_order_relaxed);
    double dh = drawableHeight().load(std::memory_order_relaxed);
    if (dw > 0.0 && dh > 0.0 &&
        tex.width == static_cast<NSUInteger>(dw) &&
        tex.height == static_cast<NSUInteger>(dh) &&
        tex.storageMode == MTLStorageModeShared &&
        (tex.pixelFormat == MTLPixelFormatBGRA8Unorm || tex.pixelFormat == MTLPixelFormatBGRA8Unorm_sRGB)) {
        return true;
    }
    return false;
}

static void vvP71RegisterEncoder(id<MTLCommandBuffer> cmdBuf,
                                 MTLRenderPassDescriptor *rpd,
                                 id<MTLRenderCommandEncoder> enc) {
    if (!cmdBuf || !rpd || !enc) return;
    NSUInteger cCount = 0;
    for (NSUInteger i = 0; i < 8; ++i) {
        MTLRenderPassColorAttachmentDescriptor *ca = rpd.colorAttachments[i];
        if (ca && ca.texture) cCount++;
    }
    MTLRenderPassColorAttachmentDescriptor *ca0 = rpd.colorAttachments[0];
    if (cCount != 1 || !ca0 || !ca0.texture || !isDrawableColorTarget(ca0.texture)) return;

    std::lock_guard<std::mutex> lock(vvLiveMutex());
    VVLiveState &vs = vvLiveState();
    if (!vs.activeThisFrame || !vs.seenShadowThisFrame || vs.vvPostProcessedThisFrame) return;

    std::lock_guard<std::mutex> pLock(vvP71Mutex());
    VVP71ActiveEnc entry;
    entry.cmdBuf = cmdBuf;
    entry.colorTex = ca0.texture;
    entry.drawCount = 0;
    vvP71EncMap()[reinterpret_cast<uintptr_t>((__bridge void *)enc)] = std::move(entry);
    vvP71Armed().store(true, std::memory_order_release);
}

static void vvMaybeRunOnP71End(id enc) {
    if (!vvP71Armed().load(std::memory_order_acquire)) return;
    VVP71ActiveEnc entry{};
    {
        std::lock_guard<std::mutex> pLock(vvP71Mutex());
        auto &map = vvP71EncMap();
        auto it = map.find(reinterpret_cast<uintptr_t>((__bridge void *)enc));
        if (it == map.end()) return;
        entry = std::move(it->second);
        map.erase(it);
        if (map.empty()) vvP71Armed().store(false, std::memory_order_release);
    }
    // Only VV's single-draw fullscreen world-to-drawable blit (P79/P71) triggers here;
    // skips 0-draw clears and multi-draw UI passes.
    if (entry.drawCount != 1) return;

    id<MTLCommandBuffer> cmdBuf = entry.cmdBuf;
    id<MTLTexture> colorTex = entry.colorTex;
    if (!cmdBuf || !colorTex) return;

    id<MTLTexture> c0 = nil, c1 = nil, c2 = nil, opaqueRaw = nil, postWaterRaw = nil;
    id<MTLTexture> shadowArrayRaw = nil, litHDRRaw = nil;
    bool hasCamPos = false, hasVVProj = false, hasVVView = false, hasVVFullView = false;
    bool hasVVPrevVP = false, hasVVShadowMat = false, hasVVShadowDir = false, hasVVLightDir = false;
    float vvCamPos[3] = {0.0f, 64.0f, 0.0f};
    float vvProj[16] = {}, vvProjInv[16] = {}, vvView[9] = {}, vvFullView[16] = {};
    float vvPrevVP[16] = {};
    float vvProjFovDeg = 0.0f;
    uint32_t vvProjOffset = 0, vvShadowOffset = 0;
    char vvProjSrc[32] = "fallback70", vvMVSrc[32] = "identity", vvShadowSrc[32] = "fallbackOrtho";
    float vvShadowMV[16] = {}, vvShadowMVInv[16] = {}, vvShadowProj[16] = {}, vvShadowProjInv[16] = {};
    float vvShadowDir[3] = {0.38f, 0.80f, 0.46f};
    float vvLightDir[3] = {0.38f, 0.80f, 0.46f};
    float vvLightColor[4] = {1.0f, 1.0f, 1.0f, 1.0f};
    uint32_t vvSkippedPasses = 0, vvSkippedDraws = 0, vvWaterPreserved = 0;
    uint32_t vvP06Count = 0, vvP07Count = 0, vvP08Count = 0, vvP42Count = 0, vvP43Count = 0;
    int32_t idxP06 = -1, idxP07 = -1, idxP08 = -1, idxP18 = -1, idxP42 = -1, idxP43 = -1;
    int32_t idxDirLight = -1, idxBloomFirst = -1, idxBloomLast = -1, idxTonemap = -1, idxUIFirst = -1;
    uint32_t totalVVPasses = 0;
    NSUInteger gbufW = 0, gbufH = 0;
    MTLPixelFormat depthFmt = MTLPixelFormatDepth32Float_Stencil8;
    {
        std::lock_guard<std::mutex> lock(vvLiveMutex());
        VVLiveState &vs = vvLiveState();
        if (!vs.activeThisFrame || !vs.seenShadowThisFrame || vs.vvPostProcessedThisFrame) return;
        vs.vvPostProcessedThisFrame = true;
        c0 = vs.c0;
        c1 = vs.c1;
        c2 = vs.c2;
        opaqueRaw = vs.opaqueDepthRaw;
        postWaterRaw = vs.postWaterDepthRaw;
        shadowArrayRaw = vs.shadowArrayRaw;
        litHDRRaw = vs.litHDRRaw;
        gbufW = vs.gbufW;
        gbufH = vs.gbufH;
        hasCamPos = vs.hasVVCamPos;
        if (hasCamPos) std::memcpy(vvCamPos, vs.vvCamPos, sizeof(vvCamPos));
        hasVVProj = vs.hasVVProj;
        if (hasVVProj) {
            std::memcpy(vvProj, vs.vvProj, sizeof(vvProj));
            std::memcpy(vvProjInv, vs.vvProjInv, sizeof(vvProjInv));
            vvProjFovDeg = vs.vvProjFovDeg;
            vvProjOffset = vs.vvProjOffset;
            std::memcpy(vvProjSrc, vs.vvProjSrc, sizeof(vvProjSrc));
        }
        hasVVPrevVP = vs.hasVVPrevViewProj;
        if (hasVVPrevVP) std::memcpy(vvPrevVP, vs.vvPrevViewProj, sizeof(vvPrevVP));
        hasVVView = vs.hasVVView;
        if (hasVVView) {
            std::memcpy(vvView, vs.vvView, sizeof(vvView));
            std::memcpy(vvMVSrc, vs.vvMVSrc, sizeof(vvMVSrc));
        }
        hasVVFullView = vs.viewLockedVerified && vs.hasVVView;
        if (hasVVFullView) std::memcpy(vvFullView, vs.vvFullView, sizeof(vvFullView));
        hasVVShadowMat = vs.hasVVShadowMat;
        if (hasVVShadowMat) {
            std::memcpy(vvShadowMV, vs.vvShadowMV, sizeof(vvShadowMV));
            std::memcpy(vvShadowMVInv, vs.vvShadowMVInv, sizeof(vvShadowMVInv));
            std::memcpy(vvShadowProj, vs.vvShadowProj, sizeof(vvShadowProj));
            std::memcpy(vvShadowProjInv, vs.vvShadowProjInv, sizeof(vvShadowProjInv));
            vvShadowOffset = vs.vvShadowOffset;
            std::memcpy(vvShadowSrc, vs.vvShadowSrc, sizeof(vvShadowSrc));
        }
        hasVVShadowDir = vs.hasVVShadowDir;
        if (hasVVShadowDir) std::memcpy(vvShadowDir, vs.vvShadowDir, sizeof(vvShadowDir));
        hasVVLightDir = vs.hasVVLightDir;
        if (hasVVLightDir) {
            std::memcpy(vvLightDir, vs.vvLightDir, sizeof(vvLightDir));
            std::memcpy(vvLightColor, vs.vvLightColor, sizeof(vvLightColor));
        }
        vvSkippedPasses = vs.vvSkippedPasses;
        vvSkippedDraws = vs.vvSkippedDraws;
        vvWaterPreserved = vs.vvP42Count + vs.vvP43Count;
        vvP06Count = vs.vvP06Count; vvP07Count = vs.vvP07Count; vvP08Count = vs.vvP08Count;
        vvP42Count = vs.vvP42Count; vvP43Count = vs.vvP43Count;
        idxP06 = vs.idxP06; idxP07 = vs.idxP07; idxP08 = vs.idxP08; idxP18 = vs.idxP18;
        idxP42 = vs.idxP42; idxP43 = vs.idxP43; idxDirLight = vs.idxDirLight;
        idxBloomFirst = vs.idxBloomFirst; idxBloomLast = vs.idxBloomLast;
        idxTonemap = vs.idxTonemap; idxUIFirst = vs.idxUIFirst;
        totalVVPasses = vs.vvFramePassCounter;
        if (opaqueRaw && opaqueRaw.pixelFormat != MTLPixelFormatInvalid) {
            depthFmt = opaqueRaw.pixelFormat;
        }
    }

    // 1-shot runtime verification check on frame 60 of [VV Active] (METALRTX_V2_RE_SPEC.md Section 5).
    g_vvActiveFrameCount++;
    if (g_vvActiveFrameCount == 60 && !geomCheckDone().exchange(true, std::memory_order_acq_rel)) {
        emitGeomRuntimeCheckAsync(g_vvActiveFrameCount,
                                  idxP06, idxP07, idxP08, idxP18, idxP42, idxP43,
                                  idxDirLight, idxBloomFirst, idxBloomLast,
                                  idxTonemap, idxUIFirst, totalVVPasses);
    }

    // Flush one-shot 128-float VV buffer diagnostic dump asynchronously (first VV frame or Dump Frame).
    {
        VVBufferProbeDump snap{};
        bool shouldFlush = false;
        {
            std::lock_guard<std::mutex> bLock(vvBufProbeMutex());
            VVBufferProbeDump &bd = vvBufProbeData();
            if (bd.activeThisFrame) {
                snap = std::move(bd);
                bd = VVBufferProbeDump{};
                shouldFlush = true;
                g_vvBufDumpAutoDone = true;
            }
        }
        if (shouldFlush) flushVVBufferProbeAsync(std::move(snap));
    }

    MetalRTXSettingsSnapshot settings = MetalRTXMenuGetSettings();
    if (planBModeActive()) return;
    if (!settings.shadersEnabled) return;

    @try {
        if (!ensurePostProcessPipelines(cmdBuf.device, colorTex.pixelFormat)) return;
        NSUInteger fw = colorTex.width;
        NSUInteger fh = colorTex.height;
        float scale = settings.renderScale;
        if (scale < 0.70f) scale = 0.65f;
        else if (scale < 0.88f) scale = 0.75f;
        else scale = 1.00f;

        NSUInteger rw = std::max<NSUInteger>(64, (static_cast<NSUInteger>(std::llround(fw * scale)) & ~static_cast<NSUInteger>(1)));
        NSUInteger rh = std::max<NSUInteger>(64, (static_cast<NSUInteger>(std::llround(fh * scale)) & ~static_cast<NSUInteger>(1)));
        if (scale >= 0.99f) { rw = fw; rh = fh; }

        BOOL wantScale = (rw < fw || rh < fh);
        BOOL wantFX = (wantScale && settings.useMetalFXSpatial);
        if (!ensureOffscreenTextures(cmdBuf.device, rw, rh, fw, fh,
                                     colorTex.pixelFormat, depthFmt, wantFX)) {
            return;
        }
        [[MRTXPackManager shared] ensureDeviceInitialized:cmdBuf.device];

        // Sync strictly verified full-res 2D G-buffer references (handles Frame 1 lazy g_res init too).
        if (g_res) {
            if (isExactVVGbuf2D(c0, gbufW, gbufH, MTLPixelFormatRGBA16Uint)) g_res.vvGbufC0 = c0;
            if (isExactVVGbuf2D(c1, gbufW, gbufH, MTLPixelFormatRGBA8Unorm)) g_res.vvGbufC1 = c1;
            if (isExactVVGbuf2D(c2, gbufW, gbufH, MTLPixelFormatRGBA16Float)) g_res.vvGbufC2 = c2;
            if (opaqueRaw) g_res.vvOpaqueDepthRaw = opaqueRaw;
            if (postWaterRaw) g_res.vvPostWaterDepthRaw = postWaterRaw;
        }

        // Guarantee slice-0 view + R32Float copy exist whenever VV Shadow Bridge or Shadow0 debug view is active.
        if (shadowArrayRaw) {
            ensureVVShadowSlice0View(shadowArrayRaw);
        }
        if (settings.vvShadowBridgeEnabled || settings.vvDebugView == 4) {
            ensureVVShadowR32Copy(cmdBuf);
        }

        // Refresh post-water depthtex0 right after P42/P43 have finished so WaterPrepass depth is always current.
        if (postWaterRaw && g_res && g_res.depthCopyPSO &&
            (postWaterRaw.usage & MTLTextureUsageShaderRead) != 0) {
            if (!g_res.vvPostWaterDepthTex ||
                g_res.vvPostWaterDepthTex.width != postWaterRaw.width ||
                g_res.vvPostWaterDepthTex.height != postWaterRaw.height) {
                g_res.vvPostWaterDepthTex = makePrivateTexture(cmdBuf.device,
                                                               postWaterRaw.width, postWaterRaw.height,
                                                               MTLPixelFormatR32Float,
                                                               MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead,
                                                               @"MRTX_VVPostWaterDepth_R32F");
            }
            if (g_res.vvPostWaterDepthTex) {
                metalrtx::PostProcessUniforms dU{};
                encodeFullscreenPass(cmdBuf, g_res.vvPostWaterDepthTex, g_res.depthCopyPSO,
                                     postWaterRaw, nil, nil,
                                     g_res.linearSampler, g_res.nearestSampler, dU, @"MRTX_VVPostWaterDepthRefresh");
            }
        }

        // Always copy final full-res P74 RG11B10Float HDR output into res.vvLitHDRTex every [VV Active] frame
        // so MRTX_VVGBufferBridge feeds real lit HDR into o0 and computes a real per-pixel lightmap in o1.
        if (litHDRRaw && g_res && g_res.rgba16fCopyPSO &&
            (litHDRRaw.usage & MTLTextureUsageShaderRead) != 0) {
            if (!g_res.vvLitHDRTex ||
                g_res.vvLitHDRTex.width != litHDRRaw.width ||
                g_res.vvLitHDRTex.height != litHDRRaw.height) {
                g_res.vvLitHDRTex = makePrivateTexture(cmdBuf.device,
                                                       litHDRRaw.width, litHDRRaw.height,
                                                       MTLPixelFormatRGBA16Float,
                                                       MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead,
                                                       @"MRTX_VVLitHDR");
            }
            if (g_res.vvLitHDRTex) {
                metalrtx::PostProcessUniforms dummy{};
                encodeFullscreenPass(cmdBuf, g_res.vvLitHDRTex, g_res.rgba16fCopyPSO,
                                     litHDRRaw, nil, nil,
                                     g_res.linearSampler, nil, dummy, @"MRTX_VVLitHDRCopy");
            }
        }

        // Compute flicker-free adaptive exposure gain & live eyeBrightness from previous frame's
        // non-blocking readback buffer, then schedule this frame's 1-thread sample.
        float vvExpGain = 1.0f;
        float liveEyeSky = 220.0f, liveEyeBlock = 0.0f;
        uint32_t camStale = 0;
        {
            float stats[8] = {};
            if (g_res && g_res.vvExpReadbackBuf && g_res.vvExpReadbackBuf.contents) {
                std::memcpy(stats, g_res.vvExpReadbackBuf.contents, sizeof(stats));
            }
            std::lock_guard<std::mutex> rLock(renderMutex());
            LiveEnvTracker &env = envTracker();
            computeVVAdaptiveExposureAndEye(stats, settings.timeOverride,
                                            env.hasVVExpGain, env.vvExpGain,
                                            vvExpGain, liveEyeSky, liveEyeBlock);
            env.vvExpGain = vvExpGain;
            env.hasVVExpGain = true;
            env.vvEyeSky = liveEyeSky;
            env.vvEyeBlock = liveEyeBlock;
            env.hasVVEye = true;

            // Carry-forward state machine across cubemap-shift frames (max 30 stale frames ~= 0.5s).
            constexpr uint32_t kMaxVVStale = 30;
            if (hasCamPos) {
                std::memcpy(env.carriedVVCamPos, vvCamPos, sizeof(vvCamPos));
                env.hasCarriedVVCamPos = true;
                env.vvCamStaleFrames = 0;
            } else if (env.hasCarriedVVCamPos && env.vvCamStaleFrames < kMaxVVStale) {
                env.vvCamStaleFrames++;
                std::memcpy(vvCamPos, env.carriedVVCamPos, sizeof(vvCamPos));
                hasCamPos = true;
            }
            camStale = env.vvCamStaleFrames;

            if (hasVVProj) {
                std::memcpy(env.carriedVVProj, vvProj, sizeof(vvProj));
                std::memcpy(env.carriedVVProjInv, vvProjInv, sizeof(vvProjInv));
                env.carriedVVProjFovDeg = vvProjFovDeg;
                env.carriedVVProjOffset = vvProjOffset;
                std::memcpy(env.carriedVVProjSrc, vvProjSrc, sizeof(vvProjSrc));
                env.hasCarriedVVProj = true;
                env.vvProjStaleFrames = 0;
            } else if (env.hasCarriedVVProj && env.vvProjStaleFrames < kMaxVVStale) {
                env.vvProjStaleFrames++;
                std::memcpy(vvProj, env.carriedVVProj, sizeof(vvProj));
                std::memcpy(vvProjInv, env.carriedVVProjInv, sizeof(vvProjInv));
                vvProjFovDeg = env.carriedVVProjFovDeg;
                vvProjOffset = env.carriedVVProjOffset;
                std::memcpy(vvProjSrc, env.carriedVVProjSrc, sizeof(vvProjSrc));
                hasVVProj = true;
            }

            if (hasVVView) {
                std::memcpy(env.carriedVVView, vvView, sizeof(vvView));
                if (hasVVFullView) std::memcpy(env.carriedVVFullView, vvFullView, sizeof(vvFullView));
                std::memcpy(env.carriedVVMVSrc, vvMVSrc, sizeof(vvMVSrc));
                env.hasCarriedVVView = true;
                env.vvViewStaleFrames = 0;
            } else if (env.hasCarriedVVView && env.vvViewStaleFrames < kMaxVVStale) {
                env.vvViewStaleFrames++;
                std::memcpy(vvView, env.carriedVVView, sizeof(vvView));
                std::memcpy(vvFullView, env.carriedVVFullView, sizeof(vvFullView));
                std::memcpy(vvMVSrc, env.carriedVVMVSrc, sizeof(vvMVSrc));
                hasVVView = true;
                hasVVFullView = (vvFullView[15] > 0.5f);
            }

            if (hasVVShadowMat) {
                std::memcpy(env.carriedVVShadowMV, vvShadowMV, sizeof(vvShadowMV));
                std::memcpy(env.carriedVVShadowMVInv, vvShadowMVInv, sizeof(vvShadowMVInv));
                std::memcpy(env.carriedVVShadowProj, vvShadowProj, sizeof(vvShadowProj));
                std::memcpy(env.carriedVVShadowProjInv, vvShadowProjInv, sizeof(vvShadowProjInv));
                env.carriedVVShadowOffset = vvShadowOffset;
                std::memcpy(env.carriedVVShadowSrc, vvShadowSrc, sizeof(vvShadowSrc));
                env.hasCarriedVVShadowMat = true;
                env.vvShadowMatStaleFrames = 0;
            } else if (env.hasCarriedVVShadowMat && env.vvShadowMatStaleFrames < kMaxVVStale) {
                env.vvShadowMatStaleFrames++;
                std::memcpy(vvShadowMV, env.carriedVVShadowMV, sizeof(vvShadowMV));
                std::memcpy(vvShadowMVInv, env.carriedVVShadowMVInv, sizeof(vvShadowMVInv));
                std::memcpy(vvShadowProj, env.carriedVVShadowProj, sizeof(vvShadowProj));
                std::memcpy(vvShadowProjInv, env.carriedVVShadowProjInv, sizeof(vvShadowProjInv));
                vvShadowOffset = env.carriedVVShadowOffset;
                std::memcpy(vvShadowSrc, env.carriedVVShadowSrc, sizeof(vvShadowSrc));
                hasVVShadowMat = true;
            }

            if (hasVVShadowDir) {
                std::memcpy(env.carriedVVShadowDir, vvShadowDir, sizeof(vvShadowDir));
                env.hasCarriedVVShadowDir = true;
            } else if (env.hasCarriedVVShadowDir) {
                std::memcpy(vvShadowDir, env.carriedVVShadowDir, sizeof(vvShadowDir));
                hasVVShadowDir = true;
            }
            if (hasVVLightDir) {
                std::memcpy(env.carriedVVLightDir, vvLightDir, sizeof(vvLightDir));
                std::memcpy(env.carriedVVLightColor, vvLightColor, sizeof(vvLightColor));
                env.hasCarriedVVLightDir = true;
            } else if (env.hasCarriedVVLightDir) {
                std::memcpy(vvLightDir, env.carriedVVLightDir, sizeof(vvLightDir));
                std::memcpy(vvLightColor, env.carriedVVLightColor, sizeof(vvLightColor));
                hasVVLightDir = true;
            }
        }
        encodeVVExposureSample(cmdBuf);

        ActiveWorldFrame vvFrame{};
        vvFrame.inWorld = false;
        vvFrame.isScaledDown = wantScale;
        vvFrame.isDepthReversed = false;
        vvFrame.opaqueDepthCaptured = true;
        vvFrame.vvActive = true;
        vvFrame.vvCamStaleFrames = camStale;
        vvFrame.vvSkippedPasses = vvSkippedPasses;
        vvFrame.vvSkippedDraws = vvSkippedDraws;
        vvFrame.vvWaterPreserved = vvWaterPreserved;
        vvFrame.vvP06Count = vvP06Count; vvFrame.vvP07Count = vvP07Count;
        vvFrame.vvP08Count = vvP08Count; vvFrame.vvP42Count = vvP42Count;
        vvFrame.vvP43Count = vvP43Count;
        vvFrame.vvExpGain = vvExpGain;
        vvFrame.hasLiveEyeBrightness = true;
        vvFrame.liveEyeSky = liveEyeSky;
        vvFrame.liveEyeBlock = liveEyeBlock;
        vvFrame.hasLiveCamPos = hasCamPos;
        if (hasCamPos) std::memcpy(vvFrame.liveCamPos, vvCamPos, sizeof(vvFrame.liveCamPos));
        vvFrame.hasLiveMatrices = hasVVProj;
        if (hasVVProj) {
            std::memcpy(vvFrame.liveViewProj, vvProj, sizeof(vvFrame.liveViewProj));
            std::memcpy(vvFrame.liveInvViewProj, vvProjInv, sizeof(vvFrame.liveInvViewProj));
            vvFrame.projFovDeg = vvProjFovDeg;
            vvFrame.projOffset = vvProjOffset;
            std::memcpy(vvFrame.projSrc, vvProjSrc, sizeof(vvFrame.projSrc));
        }
        vvFrame.hasLivePrevViewProj = hasVVPrevVP;
        if (hasVVPrevVP) std::memcpy(vvFrame.livePrevViewProj, vvPrevVP, sizeof(vvFrame.livePrevViewProj));
        vvFrame.hasLiveCamBasis = hasVVView;
        if (hasVVView) {
            std::memcpy(vvFrame.liveCamBasis, vvView, sizeof(vvFrame.liveCamBasis));
            std::memcpy(vvFrame.mvSrc, vvMVSrc, sizeof(vvFrame.mvSrc));
        }
        vvFrame.hasLiveFullView = hasVVFullView;
        if (hasVVFullView) std::memcpy(vvFrame.liveFullView, vvFullView, sizeof(vvFrame.liveFullView));
        vvFrame.hasLiveShadowMat = hasVVShadowMat;
        if (hasVVShadowMat) {
            std::memcpy(vvFrame.liveShadowMV, vvShadowMV, sizeof(vvFrame.liveShadowMV));
            std::memcpy(vvFrame.liveShadowMVInv, vvShadowMVInv, sizeof(vvFrame.liveShadowMVInv));
            std::memcpy(vvFrame.liveShadowProj, vvShadowProj, sizeof(vvFrame.liveShadowProj));
            std::memcpy(vvFrame.liveShadowProjInv, vvShadowProjInv, sizeof(vvFrame.liveShadowProjInv));
            vvFrame.shadowOffset = vvShadowOffset;
            std::memcpy(vvFrame.shadowSrc, vvShadowSrc, sizeof(vvFrame.shadowSrc));
        }
        vvFrame.hasLiveShadowDir = hasVVShadowDir;
        if (hasVVShadowDir) std::memcpy(vvFrame.liveShadowDir, vvShadowDir, sizeof(vvFrame.liveShadowDir));
        vvFrame.hasLiveLightDir = hasVVLightDir;
        if (hasVVLightDir) {
            std::memcpy(vvFrame.liveLightDir, vvLightDir, sizeof(vvFrame.liveLightDir));
            std::memcpy(vvFrame.liveLightColor, vvLightColor, sizeof(vvFrame.liveLightColor));
        }
        vvFrame.fullW = fw;
        vvFrame.fullH = fh;
        vvFrame.renderW = rw;
        vvFrame.renderH = rh;
        vvFrame.scaleX = static_cast<double>(rw) / static_cast<double>(std::max<NSUInteger>(fw, 1));
        vvFrame.scaleY = static_cast<double>(rh) / static_cast<double>(std::max<NSUInteger>(fh, 1));
        vvFrame.startTime = CACurrentMediaTime();
        vvFrame.colorFormat = colorTex.pixelFormat;
        vvFrame.depthFormat = depthFmt;
        vvFrame.settings = settings;

        if (settings.vvDebugView != 0) {
            encodeVVDebugView(cmdBuf, colorTex, vvFrame);
        } else {
            executePostProcessOnCommandBuffer(cmdBuf, colorTex, vvFrame);
        }
    } @catch (NSException *ex) {
        writeErrorLogAsync([NSString stringWithFormat:@"VV P71 post-process exception: %@", ex]);
    }
}

void onFrameBoundaryPresent() {
    MetalRTXMenuNotifyFramePresented();
    const uint32_t presentFrame = planBPresentFrameCounter().fetch_add(1, std::memory_order_relaxed) + 1u;
    {
        const uint32_t frameHooked = planBLiveFrameHookedDraws().exchange(0, std::memory_order_relaxed);
        planBLastFrameHookedDraws().store(frameHooked, std::memory_order_relaxed);
        const bool wasVV = planBDetectedVVAtomic().exchange(false, std::memory_order_relaxed);
        planBLastFrameDetectedVVAtomic().store(wasVV, std::memory_order_relaxed);
        const PlanBSkipSnapshot skipSnap = planBSnapshotFrameSkip();
        const int planBMode = planBModeAtomic().load(std::memory_order_relaxed);
        if ((planBMode >= 1 && planBMode <= 3) || planBHasActivePack().load(std::memory_order_relaxed))
            planBUpdateFallbackSunWorld();
        planBMaybeEmitSkipDiagnostics(planBMode, frameHooked, presentFrame, skipSnap);
    }
    flushOrArmPassGraphOnPresent();
    flushOrArmVVProbeOnPresent();
    {
        std::lock_guard<std::mutex> lock(vvLiveMutex());
        VVLiveState &vs = vvLiveState();
        BOOL wasVV = vs.activeThisFrame ? YES : NO;
        MetalRTXMenuSetVVActive(wasVV);
        if (!wasVV && g_res) {
            g_res.vvGbufC0 = nil;
            g_res.vvGbufC1 = nil;
            g_res.vvGbufC2 = nil;
            g_res.vvOpaqueDepthRaw = nil;
            g_res.vvPostWaterDepthRaw = nil;
            g_res.vvLitHDRTex = nil;
            g_res.vvShadowR32Tex = nil;
            g_res.vvShadowSlice0View = nil;
            g_res.vvShadowArraySourcePtr = 0;
            if (g_res.vvExpReadbackBuf && g_res.vvExpReadbackBuf.contents) {
                std::memset(g_res.vvExpReadbackBuf.contents, 0, sizeof(float) * 8);
            }
            std::lock_guard<std::mutex> rLock(renderMutex());
            LiveEnvTracker &env = envTracker();
            env.hasPrevMatrices = false;
            env.hasCarriedVVCamPos = false; env.vvCamStaleFrames = 0;
            env.hasCarriedVVProj = false; env.vvProjStaleFrames = 0;
            env.hasCarriedVVView = false; env.vvViewStaleFrames = 0;
            env.hasCarriedVVShadowMat = false; env.vvShadowMatStaleFrames = 0;
            env.hasCarriedVVShadowDir = false;
            env.hasCarriedVVLightDir = false;
            env.hasVVExpGain = false; env.vvExpGain = 1.0f;
            env.hasVVEye = false;
        }
        vs.activeThisFrame = false;
        vs.seenShadowThisFrame = false;
        vs.seenWaterPrepassThisFrame = false;
        vs.sawDirLightThisFrame = false;
        vs.p06MatchedThisFrame = false;
        vs.p47MatchedThisFrame = false;
        vs.shadow0CapturedThisFrame = false;
        vs.opaqueDepthCopied = false;
        vs.postWaterDepthCopied = false;
        vs.vvPostProcessedThisFrame = false;
        vs.hasVVCamPos = false;
        vs.hasVVProj = false;
        vs.projLockedVerified = false;
        vs.vvProjFovDeg = 0.0f;
        vs.vvProjOffset = 0;
        std::snprintf(vs.vvProjSrc, sizeof(vs.vvProjSrc), "fallback70");
        vs.hasVVViewProj = false;
        vs.hasVVPrevViewProj = false;
        vs.hasVVView = false;
        vs.viewLockedVerified = false;
        std::snprintf(vs.vvMVSrc, sizeof(vs.vvMVSrc), "identity");
        vs.hasVVShadowMat = false;
        vs.vvShadowOffset = 0;
        std::snprintf(vs.vvShadowSrc, sizeof(vs.vvShadowSrc), "fallbackOrtho");
        vs.hasVVShadowDir = false;
        vs.hasVVLightDir = false;
        vs.vvFramePassCounter = 0;
        vs.vvP06Count = 0; vs.vvP07Count = 0; vs.vvP08Count = 0;
        vs.vvP42Count = 0; vs.vvP43Count = 0;
        vs.vvSkippedPasses = 0; vs.vvSkippedDraws = 0; vs.vvUIPassesPreserved = 0;
        vs.idxP06 = -1; vs.idxP07 = -1; vs.idxP08 = -1; vs.idxP18 = -1;
        vs.idxP42 = -1; vs.idxP43 = -1; vs.idxDirLight = -1;
        vs.idxBloomFirst = -1; vs.idxBloomLast = -1; vs.idxTonemap = -1; vs.idxUIFirst = -1;
        for (int bi = 0; bi < 4; ++bi) {
            vs.p06VertexBufs[bi] = nil;
            vs.p06FragBufs[bi] = nil;
            vs.p38FragBufs[bi] = nil;
        }
        vs.c0 = nil; vs.c1 = nil; vs.c2 = nil;
        vs.opaqueDepthRaw = nil;
        vs.postWaterDepthRaw = nil;
        vs.shadowArrayRaw = nil;
        vs.litHDRRaw = nil;
    }
    {
        std::lock_guard<std::mutex> sLock(vvSkipMutex());
        vvSkippedDrawEncs().clear();
        vvSkipArmed().store(false, std::memory_order_release);
    }
    {
        std::lock_guard<std::mutex> bLock(vvBufProbeMutex());
        VVBufferProbeDump &bd = vvBufProbeData();
        const bool armDump = (!g_vvBufDumpAutoDone) || vvBufDumpRequested().exchange(false, std::memory_order_acq_rel);
        bd = VVBufferProbeDump{};
        bd.activeThisFrame = armDump;
    }
    {
        std::lock_guard<std::mutex> pLock(vvP71Mutex());
        vvP71EncMap().clear();
        vvP71Armed().store(false, std::memory_order_release);
    }
    vvLightingActive().store(false, std::memory_order_release);
    vvP06EncoderPtr().store(0, std::memory_order_release);
    vvP38EncoderPtr().store(0, std::memory_order_release);

    // Reset stuck world state if Pass 11 did not fire this frame (e.g. menu/loading screens).
    {
        std::lock_guard<std::mutex> lock(renderMutex());
        ActiveWorldFrame &wf = worldFrame();
        if (wf.inWorld) {
            wf.inWorld = false;
            wf.isScaledDown = false;
            wf.origColorPtr = nullptr;
            wf.origDepthPtr = nullptr;
        }
    }

    // Handle optional manual Dump Frame trigger.
    std::lock_guard<std::mutex> lock(captureMutex());
    CaptureState st = static_cast<CaptureState>(captureState().load(std::memory_order_relaxed));
    if (st == CaptureState::Capturing) {
        if (activeEncoders().empty()) {
            finalizeCaptureLocked(true);
        } else {
            g_finalizeOnNextEmptyEncoders = true;
        }
        return;
    }
    if (manualCaptureRequested().exchange(false, std::memory_order_acq_rel)) {
        startCaptureLocked("manual");
    }
}

id<MTLRenderCommandEncoder> mrx_renderCommandEncoderWithDescriptor(id self, SEL _cmd, MTLRenderPassDescriptor *descriptor) {
    IMP orig = getOrigImp(self, _cmd);
    if (!orig) return nil;

    id<MTLCommandBuffer> cmdBuf = (id<MTLCommandBuffer>)self;
    mrx_registerPlanBDeviceIfNeeded(cmdBuf.device);
    MTLRenderPassDescriptor *useDescriptor = descriptor;
    BOOL redirectThisPass = NO;
    uint32_t redirectedIndex = 0;
    RedirectedEncoderInfo scaleInfo{};
    BOOL hasPostProcessToRun = NO;
    BOOL capturePreWaterDepthNow = NO;
    BOOL markVVPass06Encoder = NO;
    bool markDirLightCapture = false;
    bool skipThisPassDraws = false;
    ActiveWorldFrame finishedFrame{};
    id<MTLTexture> realDrawableColorForPost = nil;

    if (descriptor) {
        MTLRenderPassColorAttachmentDescriptor *ca0 = descriptor.colorAttachments[0];
        MTLRenderPassDepthAttachmentDescriptor *da = descriptor.depthAttachment;
        id<MTLTexture> colorTex = ca0 ? ca0.texture : nil;
        id<MTLTexture> depthTex = da ? da.texture : nil;
        const void *colorPtr = colorTex ? (__bridge const void *)colorTex : nullptr;

        // Opportunistic read-only detection of Vibrant Visuals G-buffer / water depth / shadow / deferred passes.
        // Zero impact on Standard (Fancy) mode when VV is disabled.
        VVPassClass vvPassCls = VVPassClass::Keep;
        {
            NSUInteger cCount = 0;
            for (NSUInteger i = 0; i < 8; ++i) {
                MTLRenderPassColorAttachmentDescriptor *ca = descriptor.colorAttachments[i];
                if (ca && ca.texture) cCount++;
            }
            if (cCount >= 2) planBDetectedVVAtomic().store(true, std::memory_order_relaxed);
            MTLRenderPassColorAttachmentDescriptor *ca1 = descriptor.colorAttachments[1];
            MTLRenderPassColorAttachmentDescriptor *ca2 = descriptor.colorAttachments[2];
            id<MTLTexture> copyOpaqueSrc = nil;
            id<MTLTexture> copyPostWaterSrc = nil;
            VVPassDescSig pSig{};
            pSig.colorCount = static_cast<uint32_t>(cCount);
            if (ca0 && ca0.texture) {
                pSig.c0Fmt = static_cast<NSUInteger>(ca0.texture.pixelFormat);
                pSig.c0Type = static_cast<NSUInteger>(ca0.texture.textureType);
                pSig.c0W = ca0.texture.width; pSig.c0H = ca0.texture.height;
                pSig.c0Load = static_cast<NSUInteger>(ca0.loadAction);
                pSig.c0IsDrawable = isDrawableColorTarget(ca0.texture);
            }
            if (ca1 && ca1.texture) {
                pSig.c1Fmt = static_cast<NSUInteger>(ca1.texture.pixelFormat);
                pSig.c1Type = static_cast<NSUInteger>(ca1.texture.textureType);
                pSig.c1W = ca1.texture.width; pSig.c1H = ca1.texture.height;
            }
            if (ca2 && ca2.texture) {
                pSig.c2Fmt = static_cast<NSUInteger>(ca2.texture.pixelFormat);
                pSig.c2Type = static_cast<NSUInteger>(ca2.texture.textureType);
                pSig.c2W = ca2.texture.width; pSig.c2H = ca2.texture.height;
            }
            if (da && da.texture) {
                pSig.hasDepth = true;
                pSig.dFmt = static_cast<NSUInteger>(da.texture.pixelFormat);
                pSig.dW = da.texture.width; pSig.dH = da.texture.height;
            }
            const MetalRTXSettingsSnapshot vvSnap = MetalRTXMenuGetSettings();
            MRTXCompiledPack *vvActivePack = (vvSnap.skipRedundantVVPasses && vvSnap.shadersEnabled && vvSnap.vvDebugView == 0)
                ? [[MRTXPackManager shared] currentCompiledPack]
                : nil;
            const bool canSkipNow = (!planBModeActive() && vvSnap.skipRedundantVVPasses && vvSnap.shadersEnabled && vvSnap.vvDebugView == 0 &&
                                     isJavaPackReadyForVVSkip(vvActivePack) && g_res && g_res.vvGbufBridgePSO != nil);
            {
                std::lock_guard<std::mutex> lock(vvLiveMutex());
                VVLiveState &vs = vvLiveState();
                int32_t passIdx = static_cast<int32_t>(vs.vvFramePassCounter++);
                pSig.hasSeenShadow = vs.seenShadowThisFrame;
                pSig.sawDirLight = vs.sawDirLightThisFrame;
                pSig.gbufW = vs.gbufW;
                pSig.gbufH = vs.gbufH;
                vvPassCls = classifyVVPass(pSig);

                if (vvPassCls == VVPassClass::GeometryPrepass && !vs.seenShadowThisFrame) {
                    vs.activeThisFrame = true;
                    // Track opaque pass-level mc_Entity tags: P06 terrain, P07 foliage, P08 entity.
                    if (ca0.loadAction == MTLLoadActionLoad) {
                        if (vs.idxP06 < 0) { vs.idxP06 = passIdx; vs.vvP06Count++; }
                        else if (vs.idxP07 < 0) { vs.idxP07 = passIdx; vs.vvP07Count++; }
                        else { if (vs.idxP08 < 0) vs.idxP08 = passIdx; vs.vvP08Count++; }
                    }
                    // NEVER latch vvP06EncoderPtr() onto clear-only passes like P05 (loadAction == Clear, 0 draws).
                    // Latch onto full-res Load passes (P06+) until verified 0x290 u_proj & 0x250 u_view lock.
                    if (ca0.loadAction == MTLLoadActionLoad &&
                        (!vs.p06MatchedThisFrame || !vs.projLockedVerified || !vs.viewLockedVerified)) {
                        vs.p06MatchedThisFrame = true;
                        markVVPass06Encoder = YES;
                    }
                    vs.c0 = ca0.texture; vs.c1 = ca1.texture; vs.c2 = ca2.texture;
                    vs.opaqueDepthRaw = da.texture;
                    vs.gbufW = ca0.texture.width; vs.gbufH = ca0.texture.height;
                    if (g_res) {
                        g_res.vvGbufC0 = vs.c0;
                        g_res.vvGbufC1 = vs.c1;
                        g_res.vvGbufC2 = vs.c2;
                        g_res.vvOpaqueDepthRaw = vs.opaqueDepthRaw;
                    }
                } else if (vvPassCls == VVPassClass::GeometryPrepass && vs.seenShadowThisFrame) {
                    // Critical Override #1: P42 WaterPrepass :: DoWaterSurfaceBuffer — NEVER skip!
                    vs.seenWaterPrepassThisFrame = true;
                    if (vs.idxP42 < 0) vs.idxP42 = passIdx;
                    vs.vvP42Count++;
                    if (da && da.texture && da.texture.pixelFormat == MTLPixelFormatDepth32Float_Stencil8) {
                        vs.postWaterDepthRaw = da.texture;
                        if (g_res) g_res.vvPostWaterDepthRaw = da.texture;
                    }
                } else if (vs.activeThisFrame && vvPassCls == VVPassClass::WaterDepthNormal) {
                    // Critical Override #1: P43 WaterPrepass :: DepthAndNormal / post-water depth — NEVER skip!
                    if (vs.seenShadowThisFrame) {
                        vs.seenWaterPrepassThisFrame = true;
                        if (vs.idxP43 < 0) vs.idxP43 = passIdx;
                        vs.vvP43Count++;
                    }
                    if (!vs.seenShadowThisFrame && !vs.opaqueDepthCopied && vs.opaqueDepthRaw &&
                        (vs.opaqueDepthRaw.usage & MTLTextureUsageShaderRead) != 0) {
                        vs.opaqueDepthCopied = true;
                        copyOpaqueSrc = vs.opaqueDepthRaw;
                    }
                    if (da && da.texture && da.texture.pixelFormat == MTLPixelFormatDepth32Float_Stencil8) {
                        vs.postWaterDepthRaw = da.texture;
                        if (g_res) g_res.vvPostWaterDepthRaw = da.texture;
                    }
                } else if (vs.activeThisFrame && vvPassCls == VVPassClass::ShadowCascade0) {
                    if (vs.idxP18 < 0) vs.idxP18 = passIdx;
                    if (!vs.opaqueDepthCopied && vs.opaqueDepthRaw &&
                        (vs.opaqueDepthRaw.usage & MTLTextureUsageShaderRead) != 0) {
                        vs.opaqueDepthCopied = true;
                        copyOpaqueSrc = vs.opaqueDepthRaw;
                    }
                    vs.seenShadowThisFrame = true;
                    vvLightingActive().store(true, std::memory_order_release);
                    if (!vs.postWaterDepthCopied && vs.postWaterDepthRaw &&
                        (vs.postWaterDepthRaw.usage & MTLTextureUsageShaderRead) != 0) {
                        vs.postWaterDepthCopied = true;
                        copyPostWaterSrc = vs.postWaterDepthRaw;
                    }
                } else if (vs.activeThisFrame && vs.seenShadowThisFrame) {
                    if (vvPassCls == VVPassClass::DeferredDirectionalLight) {
                        vs.sawDirLightThisFrame = true;
                        vs.p47MatchedThisFrame = true;
                        if (vs.idxDirLight < 0) vs.idxDirLight = passIdx;
                        markDirLightCapture = true;
                    } else if (vvPassCls == VVPassClass::BloomPyramid) {
                        if (vs.idxBloomFirst < 0) vs.idxBloomFirst = passIdx;
                        vs.idxBloomLast = passIdx;
                    } else if (vvPassCls == VVPassClass::CompositeTonemap) {
                        if (vs.idxTonemap < 0) vs.idxTonemap = passIdx;
                    } else if (vvPassCls == VVPassClass::UIOrHUD) {
                        if (vs.idxUIFirst < 0) vs.idxUIFirst = passIdx;
                        vs.vvUIPassesPreserved++;
                    }
                    if (canSkipNow && isVVPassSkippable(vvPassCls)) {
                        skipThisPassDraws = true;
                        vs.vvSkippedPasses++;
                    }
                }
            }
            if (!planBModeActive() && (copyOpaqueSrc || copyPostWaterSrc) && g_res && g_res.depthCopyPSO) {
                metalrtx::PostProcessUniforms dummy{};
                if (copyOpaqueSrc) {
                    if (!g_res.vvOpaqueDepthTex || g_res.vvOpaqueDepthTex.width != copyOpaqueSrc.width ||
                        g_res.vvOpaqueDepthTex.height != copyOpaqueSrc.height) {
                        g_res.vvOpaqueDepthTex = makePrivateTexture(cmdBuf.device,
                                                                    copyOpaqueSrc.width, copyOpaqueSrc.height,
                                                                    MTLPixelFormatR32Float,
                                                                    MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead,
                                                                    @"MRTX_VVOpaqueDepth_R32F");
                    }
                    if (g_res.vvOpaqueDepthTex) {
                        encodeFullscreenPass(cmdBuf, g_res.vvOpaqueDepthTex, g_res.depthCopyPSO,
                                             copyOpaqueSrc, nil, nil,
                                             g_res.linearSampler, g_res.nearestSampler, dummy, @"MRTX_VVOpaqueDepthCopy");
                    }
                }
                if (copyPostWaterSrc) {
                    if (!g_res.vvPostWaterDepthTex || g_res.vvPostWaterDepthTex.width != copyPostWaterSrc.width ||
                        g_res.vvPostWaterDepthTex.height != copyPostWaterSrc.height) {
                        g_res.vvPostWaterDepthTex = makePrivateTexture(cmdBuf.device,
                                                                       copyPostWaterSrc.width, copyPostWaterSrc.height,
                                                                       MTLPixelFormatR32Float,
                                                                       MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead,
                                                                       @"MRTX_VVPostWaterDepth_R32F");
                    }
                    if (g_res.vvPostWaterDepthTex) {
                        encodeFullscreenPass(cmdBuf, g_res.vvPostWaterDepthTex, g_res.depthCopyPSO,
                                             copyPostWaterSrc, nil, nil,
                                             g_res.linearSampler, g_res.nearestSampler, dummy, @"MRTX_VVPostWaterDepthCopy");
                    }
                }
            }
        }

        if (colorTex && depthTex) {
            std::lock_guard<std::mutex> lock(renderMutex());
            ActiveWorldFrame &wf = worldFrame();

            const BOOL isWorldEnd =
                wf.inWorld &&
                (colorPtr == wf.origColorPtr) &&
                (ca0.loadAction == MTLLoadActionLoad) &&
                (da.loadAction == MTLLoadActionClear);

            const BOOL isWorldStart =
                isDrawableColorTarget(colorTex) &&
                (ca0.loadAction == MTLLoadActionClear) &&
                (da.loadAction == MTLLoadActionClear);

            if (isWorldEnd) {
                // The native hand starts with a depth clear and loaded world color.
                finishedFrame = wf;
                {
                    std::lock_guard<std::mutex> vvLock(vvLiveMutex());
                    finishedFrame.vvActive = vvLiveState().activeThisFrame;
                }
                if (!finishedFrame.vvActive) {
                    PlanBLiveCameraFrame planBCam{};
                    if (planBCopyRecentLiveCamera(planBCam)) {
                        std::memcpy(finishedFrame.liveViewProj, planBCam.mats.projMat, sizeof(finishedFrame.liveViewProj));
                        finishedFrame.sectionRelative = planBCam.sectionRelative;
                        finishedFrame.liveFrameTime = planBCam.time;
                        finishedFrame.hasLiveFrameTime = std::isfinite(planBCam.time) && planBCam.time > 0;
                        std::memcpy(finishedFrame.planBFog, planBCam.fog, sizeof(planBCam.fog));
                        finishedFrame.hasLiveCamPos = planBCam.positionValid;
                        if (planBCam.positionValid) std::memcpy(finishedFrame.liveCamPos, planBCam.position, sizeof(planBCam.position));
                        std::memcpy(finishedFrame.liveInvViewProj, planBCam.mats.projInv, sizeof(finishedFrame.liveInvViewProj));
                        std::memcpy(finishedFrame.liveFullView, planBCam.mats.viewMat, sizeof(finishedFrame.liveFullView));
                        finishedFrame.liveCamBasis[0] = planBCam.mats.viewMat[0];
                        finishedFrame.liveCamBasis[1] = planBCam.mats.viewMat[4];
                        finishedFrame.liveCamBasis[2] = planBCam.mats.viewMat[8];
                        finishedFrame.liveCamBasis[3] = planBCam.mats.viewMat[1];
                        finishedFrame.liveCamBasis[4] = planBCam.mats.viewMat[5];
                        finishedFrame.liveCamBasis[5] = planBCam.mats.viewMat[9];
                        finishedFrame.liveCamBasis[6] = planBCam.mats.viewMat[2];
                        finishedFrame.liveCamBasis[7] = planBCam.mats.viewMat[6];
                        finishedFrame.liveCamBasis[8] = planBCam.mats.viewMat[10];
                        finishedFrame.hasLiveMatrices = true;
                        finishedFrame.hasLiveFullView = true;
                        finishedFrame.hasLiveCamBasis = true;
                        finishedFrame.hasLiveNearFar = true;
                        finishedFrame.liveNearPlane = planBCam.mats.nearPlane;
                        finishedFrame.liveFarPlane = planBCam.mats.farPlane;
                        finishedFrame.isDepthReversed = planBCam.mats.reversedZ;
                        finishedFrame.projFovDeg = planBCam.mats.fovDeg;
                        finishedFrame.projOffset = static_cast<uint32_t>(kPlanBVertOffMVP);
                        std::snprintf(finishedFrame.projSrc, sizeof(finishedFrame.projSrc), "planB");
                        std::snprintf(finishedFrame.mvSrc, sizeof(finishedFrame.mvSrc), "planB");
                    }
                }
                realDrawableColorForPost = colorTex;
                hasPostProcessToRun = YES;
                wf.inWorld = false;
                wf.isScaledDown = false;
                wf.origColorPtr = nullptr;
                wf.origDepthPtr = nullptr;
                planBInWorld().store(false, std::memory_order_relaxed);
            } else if (isWorldStart) {
                // Pass 1 boundary: snapshot settings for this entire frame.
                MetalRTXSettingsSnapshot settings = MetalRTXMenuGetSettings();
                wf.inWorld = false;
                wf.isScaledDown = false;
                wf.origColorPtr = nullptr;
                wf.origDepthPtr = nullptr;
                planBInWorld().store(false, std::memory_order_relaxed);
                planBClearRecordedDraws();
                MRTXCompiledPack *cpForPlanB = [[MRTXPackManager shared] currentCompiledPack];
                planBHasActivePack().store(cpForPlanB != nil && cpForPlanB.ready, std::memory_order_relaxed);

                if (!planBModeActive() && settings.shadersEnabled && ensurePostProcessPipelines(cmdBuf.device, colorTex.pixelFormat)) {
                    NSUInteger fw = colorTex.width;
                    NSUInteger fh = colorTex.height;
                    float scale = settings.renderScale;
                    if (scale < 0.70f) scale = 0.65f;
                    else if (scale < 0.88f) scale = 0.75f;
                    else scale = 1.00f;

                    // Keep dimensions even for clean half-res bloom.
                    NSUInteger rw = std::max<NSUInteger>(64, (static_cast<NSUInteger>(std::llround(fw * scale)) & ~static_cast<NSUInteger>(1)));
                    NSUInteger rh = std::max<NSUInteger>(64, (static_cast<NSUInteger>(std::llround(fh * scale)) & ~static_cast<NSUInteger>(1)));
                    if (scale >= 0.99f) { rw = fw; rh = fh; }

                    BOOL wantScale = (rw < fw || rh < fh);
                    BOOL wantFX = (wantScale && settings.useMetalFXSpatial);
                    if (ensureOffscreenTextures(cmdBuf.device, rw, rh, fw, fh,
                                                colorTex.pixelFormat, depthTex.pixelFormat, wantFX, YES)) {
                        [[MRTXPackManager shared] ensureDeviceInitialized:cmdBuf.device];
                        wf.inWorld = true;
                        wf.isScaledDown = wantScale;
                        wf.isDepthReversed = (da.clearDepth < 0.5);
                        wf.opaqueDepthCaptured = false;
                        wf.pendingOpaqueDepth = false;
                        wf.discTicks = wf.starTicks = -1.f;
                        wf.discName = nullptr;
                        wf.cloudDraws = wf.domeDraws = 0;
                        wf.hasLiveMatrices = false;
                        wf.hasLiveCamBasis = false;
                        wf.hasLiveFullView = false;
                        wf.hasLiveNearFar = false;
                        wf.liveNearPlane = 0.025f;
                        wf.liveFarPlane = 512.0f;
                        wf.projOffset = 0;
                        wf.projFovDeg = 0.0f;
                        std::snprintf(wf.projSrc, sizeof(wf.projSrc), "fallback70");
                        std::snprintf(wf.mvSrc, sizeof(wf.mvSrc), "identity");
                        wf.hasLiveFrameTime = false;
                        wf.worldOrdinal = 0; // Diagnostic ordinal only.
                        wf.hasLiveCamPos = false;
                        planBInWorld().store(true, std::memory_order_relaxed);
                        wf.origColorPtr = colorPtr;
                        wf.origDepthPtr = (__bridge const void *)depthTex;
                        wf.fullW = fw;
                        wf.fullH = fh;
                        wf.renderW = rw;
                        wf.renderH = rh;
                        wf.scaleX = static_cast<double>(rw) / static_cast<double>(std::max<NSUInteger>(fw, 1));
                        wf.scaleY = static_cast<double>(rh) / static_cast<double>(std::max<NSUInteger>(fh, 1));
                        wf.startTime = CACurrentMediaTime();
                        wf.colorFormat = colorTex.pixelFormat;
                        wf.depthFormat = depthTex.pixelFormat;
                        wf.settings = settings;
                        redirectThisPass = YES;
                        scaleInfo = RedirectedEncoderInfo{rw, rh, wf.scaleX, wf.scaleY};
                    }
                }
            } else if (wf.inWorld && colorPtr == wf.origColorPtr) {
                wf.worldOrdinal++;
                redirectedIndex = wf.worldOrdinal;
                // Legacy packs use native depth. Snapshot after each depth-writing
                // world encoder, retaining the last opaque boundary before water.
                if (wf.pendingOpaqueDepth) {
                    wf.pendingOpaqueDepth = false;
                    MRTXCompiledPack *nativePack = [[MRTXPackManager shared] currentCompiledPack];
                    if (nativePack && !nativePack.gbuffersTerrainPass) {
                        wf.opaqueDepthCaptured = true;
                        capturePreWaterDepthNow = YES;
                    }
                }
                redirectThisPass = YES;
                scaleInfo = RedirectedEncoderInfo{wf.renderW, wf.renderH, wf.scaleX, wf.scaleY};
            }
        }

        if (capturePreWaterDepthNow) {
            encodeOpaqueDepthSnapshot(cmdBuf);
        }

        if (hasPostProcessToRun && realDrawableColorForPost) {
            @try {
                executePostProcessOnCommandBuffer(cmdBuf, realDrawableColorForPost, finishedFrame);
            } @catch (NSException *ex) {
                writeErrorLogAsync([NSString stringWithFormat:@"Post-process execution failed: %@", ex]);
                if (g_res) g_res.compileFailed = YES;
            }
        }

        if (redirectThisPass && g_res && g_res.worldColor && g_res.worldDepth) {
            MTLRenderPassDescriptor *copy = [descriptor copy];
            copy.colorAttachments[0].texture = g_res.worldColor;
            copy.colorAttachments[0].resolveTexture = nil;
            copy.depthAttachment.texture = g_res.worldDepth;
            if (descriptor.stencilAttachment && descriptor.stencilAttachment.texture) {
                copy.stencilAttachment.texture = g_res.worldDepth;
            }
            if (copy.renderTargetWidth > 0) copy.renderTargetWidth = g_res.renderW;
            if (copy.renderTargetHeight > 0) copy.renderTargetHeight = g_res.renderH;
            useDescriptor = copy;
        }
    }

    id<MTLRenderCommandEncoder> encoder =
        reinterpret_cast<id<MTLRenderCommandEncoder> (*)(id, SEL, MTLRenderPassDescriptor *)>(orig)(self, _cmd, useDescriptor);
    if (!encoder) return nil;

    registerRenderEncoderClass(encoder);
    if (redirectThisPass) {
        std::lock_guard<std::recursive_mutex> lock(planBState().mutex);
        planBEncoders()[reinterpret_cast<uintptr_t>((__bridge void *)encoder)].world = true;
    }
    if (markVVPass06Encoder) {
        vvP06EncoderPtr().store(reinterpret_cast<uintptr_t>((__bridge void *)encoder), std::memory_order_release);
    }
    if (markDirLightCapture) {
        // Always capture DirectionalLightingPass [[buffer(0)]] (0x160/0x5e0/0x800) & shadowtex0
        // BEFORE skipping its draw calls (Critical Override #2).
        vvP38EncoderPtr().store(reinterpret_cast<uintptr_t>((__bridge void *)encoder), std::memory_order_release);
    }
    if (skipThisPassDraws) {
        std::lock_guard<std::mutex> sLock(vvSkipMutex());
        vvSkippedDrawEncs().insert(reinterpret_cast<uintptr_t>((__bridge void *)encoder));
        vvSkipArmed().store(true, std::memory_order_release);
    }
    // Check explicit encoder.label safeguard too (in case runtime labels distinguish WaterPrepass/UI/Atlas).
    if (skipThisPassDraws && encoder.label.length > 0) {
        std::string lbl = fromNSString(encoder.label);
        if (vvLabelContainsCI(lbl.c_str(), "waterprepass") ||
            vvLabelContainsCI(lbl.c_str(), "dowatersurfacebuffer") ||
            vvLabelContainsCI(lbl.c_str(), "depthandnormal") ||
            vvLabelContainsCI(lbl.c_str(), "ui") ||
            vvLabelContainsCI(lbl.c_str(), "hud") ||
            vvLabelContainsCI(lbl.c_str(), "renoir") ||
            vvLabelContainsCI(lbl.c_str(), "imgui") ||
            vvLabelContainsCI(lbl.c_str(), "atlas") ||
            vvLabelContainsCI(lbl.c_str(), "tonemap")) {
            std::lock_guard<std::mutex> sLock(vvSkipMutex());
            if (vvSkippedDrawEncs().erase(reinterpret_cast<uintptr_t>((__bridge void *)encoder)) > 0) {
                std::lock_guard<std::mutex> vLock(vvLiveMutex());
                if (vvLiveState().vvSkippedPasses > 0) vvLiveState().vvSkippedPasses--;
            }
            if (vvSkippedDrawEncs().empty()) vvSkipArmed().store(false, std::memory_order_release);
        }
    }
    if (descriptor) {
        MTLRenderPassColorAttachmentDescriptor *p38ca0 = descriptor.colorAttachments[0];
        MTLRenderPassColorAttachmentDescriptor *p38ca1 = descriptor.colorAttachments[1];
        if (p38ca0 && p38ca0.texture &&
            !isVVCubemapSize(p38ca0.texture.width, p38ca0.texture.height) &&
            p38ca0.texture.textureType == MTLTextureType2D &&
            p38ca0.texture.pixelFormat == MTLPixelFormatRG11B10Float) {
            bool isP47LightingPass = false;
            {
                std::lock_guard<std::mutex> lock(vvLiveMutex());
                VVLiveState &vs = vvLiveState();
                if (vs.activeThisFrame && vs.seenShadowThisFrame &&
                    vs.gbufW >= 1024 && vs.gbufH >= 512 &&
                    p38ca0.texture.width == vs.gbufW && p38ca0.texture.height == vs.gbufH) {
                    // Always track the latest full-res RG11B10Float pass output (P78, right before P79 blit).
                    vs.litHDRRaw = p38ca0.texture;

                    // Lock P38/P47 encoder inspection to the deferred lighting pass (2 RG11B10Float outputs
                    // in Bedrock 26.70 VV, or the first full-res RG11B10Float pass if single-output) so later passes
                    // like P60 cannot hijack fragTex or fragBuf[0] inspection.
                    const bool hasSecondRG11 = (p38ca1 && p38ca1.texture &&
                                                p38ca1.texture.pixelFormat == MTLPixelFormatRG11B10Float &&
                                                !descriptor.colorAttachments[2].texture);
                    const bool isSingleOut = (!p38ca1 || !p38ca1.texture);
                    if (hasSecondRG11 && !vs.p47MatchedThisFrame) {
                        vs.p47MatchedThisFrame = true;
                        isP47LightingPass = true;
                    } else if (isSingleOut && !vs.p47MatchedThisFrame) {
                        vs.p47MatchedThisFrame = true;
                        isP47LightingPass = true;
                    }
                }
            }
            if (isP47LightingPass) {
                vvP38EncoderPtr().store(reinterpret_cast<uintptr_t>((__bridge void *)encoder), std::memory_order_release);
            }
        }
        if (!redirectThisPass) {
            vvP71RegisterEncoder(cmdBuf, descriptor, encoder);
        }
        recordPassGraphDescriptor(descriptor, encoder.label, encoder, false, 0);
        vvProbeRegisterEncoder(cmdBuf, descriptor, encoder);
    }

    if (redirectThisPass && scaleInfo.scaleX < 0.999) {
        std::lock_guard<std::mutex> lock(renderMutex());
        redirectedEncoders()[reinterpret_cast<uintptr_t>((__bridge void *)encoder)] = scaleInfo;
        hasScaledEncoders().store(true, std::memory_order_release);
    }

    // Optional on-demand 1-frame logger records the ORIGINAL descriptor requested by MCPE.
    if (isCapturingFrame().load(std::memory_order_acquire) && descriptor) {
        std::lock_guard<std::mutex> lock(captureMutex());
        FrameDump &cur = currentFrame();
        if (captureState().load(std::memory_order_relaxed) == static_cast<int>(CaptureState::Capturing) &&
            cur.passes.size() < kMaxPassesPerFrame) {
            PassSnapshot pass;
            pass.passIndex = static_cast<uint32_t>(cur.passes.size());
            pass.commandBufferLabel = fromNSString(cmdBuf.label);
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
            size_t vecIdx = cur.passes.size();
            cur.passes.push_back(std::move(pass));
            ActiveEncoderState state;
            state.passVectorIndex = vecIdx;
            if (redirectThisPass && !planBLastFrameDetectedVVAtomic().load(std::memory_order_relaxed)) {
                state.worldPass = redirectedIndex;
            }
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

void mrx_presentDrawableAtTime(id self, SEL _cmd, id<MTLDrawable> drawable, CFTimeInterval t) {
    onFrameBoundaryPresent();
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, id<MTLDrawable>, CFTimeInterval)>(orig)(self, _cmd, drawable, t);
}

void mrx_presentDrawableAfterMinDuration(id self, SEL _cmd, id<MTLDrawable> drawable, CFTimeInterval d) {
    onFrameBoundaryPresent();
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, id<MTLDrawable>, CFTimeInterval)>(orig)(self, _cmd, drawable, d);
}

// ---------------------------------------------------------------------------
// Swizzled CommandQueue, Device & CAMetalLayer Implementations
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

id<CAMetalDrawable> mrx_nextDrawable(id self, SEL _cmd) {
    CAMetalLayer *layer = (CAMetalLayer *)self;
    if (layer && layer.device) mrx_registerPlanBDeviceIfNeeded(layer.device);
    IMP orig = getOrigImp(self, _cmd);
    if (!orig) return nil;
    id<CAMetalDrawable> drawable = reinterpret_cast<id<CAMetalDrawable> (*)(id, SEL)>(orig)(self, _cmd);
    if (drawable && drawable.texture) {
        drawableWidth().store(static_cast<double>(drawable.texture.width), std::memory_order_relaxed);
        drawableHeight().store(static_cast<double>(drawable.texture.height), std::memory_order_relaxed);
        lastDrawableTexPtr().store(reinterpret_cast<uintptr_t>((__bridge const void *)drawable.texture), std::memory_order_relaxed);
    } else if (layer) {
        CGSize sz = layer.drawableSize;
        if (sz.width > 0.0 && sz.height > 0.0) {
            drawableWidth().store(sz.width, std::memory_order_relaxed);
            drawableHeight().store(sz.height, std::memory_order_relaxed);
        }
    }
    return drawable;
}

void mrx_setDevice(id self, SEL _cmd, id<MTLDevice> device) {
    mrx_registerPlanBDeviceIfNeeded(device);
    IMP orig = getOrigImp(self, _cmd);
    if (orig) reinterpret_cast<void (*)(id, SEL, id<MTLDevice>)>(orig)(self, _cmd, device);
}

// ---------------------------------------------------------------------------
// Dynamic Runtime Class Registration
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
        swizzleInstanceMethod(cls, @selector(setDevice:), reinterpret_cast<IMP>(mrx_setDevice));
    }
}

static void recordGeomVertexDescriptor(MTLRenderPipelineDescriptor *desc) {
    if (geomCheckDone().load(std::memory_order_relaxed) || !desc || !desc.vertexDescriptor) return;
    MTLVertexDescriptor *vd = desc.vertexDescriptor;
    GeomVertexLayoutRec rec{};
    std::string lbl = desc.label ? fromNSString(desc.label) : std::string{};
    std::snprintf(rec.label, sizeof(rec.label), "%s", lbl.c_str());
    for (NSUInteger ci = 0; ci < 4; ++ci) {
        MTLRenderPipelineColorAttachmentDescriptor *ca = desc.colorAttachments[ci];
        rec.colorFmts[ci] = ca ? static_cast<NSUInteger>(ca.pixelFormat) : 0;
    }
    rec.depthFmt = static_cast<NSUInteger>(desc.depthAttachmentPixelFormat);

    uint64_t h = 14695981039346656037ULL;
    for (NSUInteger ci = 0; ci < 4; ++ci) { h ^= rec.colorFmts[ci]; h *= 1099511628211ULL; }
    h ^= rec.depthFmt; h *= 1099511628211ULL;

    for (NSUInteger li = 0; li < 8; ++li) {
        MTLVertexBufferLayoutDescriptor *l = vd.layouts[li];
        if (!l || l.stride == 0) continue;
        rec.strides[li] = l.stride;
        rec.stepFuncs[li] = static_cast<NSUInteger>(l.stepFunction);
        if (li + 1 > rec.layoutCount) rec.layoutCount = static_cast<uint8_t>(li + 1);
        h ^= (li << 24) ^ (l.stride << 4) ^ rec.stepFuncs[li];
        h *= 1099511628211ULL;
    }
    for (NSUInteger ai = 0; ai < 16; ++ai) {
        MTLVertexAttributeDescriptor *a = vd.attributes[ai];
        if (!a || a.format == MTLVertexFormatInvalid) continue;
        rec.attrs[ai].format = static_cast<NSUInteger>(a.format);
        rec.attrs[ai].offset = a.offset;
        rec.attrs[ai].bufferIndex = a.bufferIndex;
        if (ai + 1 > rec.attrCount) rec.attrCount = static_cast<uint8_t>(ai + 1);
        h ^= (ai << 28) ^ (rec.attrs[ai].format << 16) ^ (a.offset << 4) ^ a.bufferIndex;
        h *= 1099511628211ULL;
    }
    rec.hash = h;

    std::lock_guard<std::mutex> lock(geomCheckMutex());
    GeomRuntimeCheckState &gs = geomCheckState();
    if (gs.layouts.size() >= 64) return;
    if (!gs.layoutHashes.insert(h).second) return;
    gs.layouts.push_back(rec);
}

id<MTLRenderPipelineState> mrx_newRenderPipelineState(id self, SEL _cmd, MTLRenderPipelineDescriptor *desc, NSError *__autoreleasing *error) {
    recordGeomVertexDescriptor(desc);
    IMP orig = getOrigImp(self, _cmd);
    if (!orig) return nil;
    id<MTLRenderPipelineState> pso = reinterpret_cast<id<MTLRenderPipelineState> (*)(id, SEL, MTLRenderPipelineDescriptor *, NSError *__autoreleasing *)>(orig)(self, _cmd, desc, error);
    if (pso) planBRecordPipelineDescriptor(desc, pso, (id<MTLDevice>)self);
    return pso;
}

id<MTLRenderPipelineState> mrx_newRenderPipelineStateOpts(id self, SEL _cmd, MTLRenderPipelineDescriptor *desc, MTLPipelineOption opts, MTLAutoreleasedRenderPipelineReflection *reflection, NSError *__autoreleasing *error) {
    recordGeomVertexDescriptor(desc);
    IMP orig = getOrigImp(self, _cmd);
    if (!orig) return nil;
    id<MTLRenderPipelineState> pso = reinterpret_cast<id<MTLRenderPipelineState> (*)(id, SEL, MTLRenderPipelineDescriptor *, MTLPipelineOption, MTLAutoreleasedRenderPipelineReflection *, NSError *__autoreleasing *)>(orig)(self, _cmd, desc, opts, reflection, error);
    if (pso) planBRecordPipelineDescriptor(desc, pso, (id<MTLDevice>)self);
    return pso;
}

void mrx_newRenderPipelineStateCompletion(id self, SEL _cmd, MTLRenderPipelineDescriptor *desc,
                                          void (^completionHandler)(id<MTLRenderPipelineState>, NSError *)) {
    recordGeomVertexDescriptor(desc);
    IMP orig = getOrigImp(self, _cmd);
    if (!orig) return;
    void (^wrapped)(id<MTLRenderPipelineState>, NSError *) = [^(id<MTLRenderPipelineState> pso, NSError *err) {
        if (pso) planBRecordPipelineDescriptor(desc, pso, (id<MTLDevice>)self);
        if (completionHandler) completionHandler(pso, err);
    } copy];
    reinterpret_cast<void (*)(id, SEL, MTLRenderPipelineDescriptor *, void (^)(id<MTLRenderPipelineState>, NSError *))>(orig)(self, _cmd, desc, wrapped);
}

void mrx_newRenderPipelineStateOptsCompletion(id self, SEL _cmd, MTLRenderPipelineDescriptor *desc,
                                              MTLPipelineOption opts,
                                              void (^completionHandler)(id<MTLRenderPipelineState>, MTLRenderPipelineReflection *, NSError *)) {
    recordGeomVertexDescriptor(desc);
    IMP orig = getOrigImp(self, _cmd);
    if (!orig) return;
    void (^wrapped)(id<MTLRenderPipelineState>, MTLRenderPipelineReflection *, NSError *) =
        [^(id<MTLRenderPipelineState> pso, MTLRenderPipelineReflection * reflection, NSError *err) {
            if (pso) planBRecordPipelineDescriptor(desc, pso, (id<MTLDevice>)self);
            if (completionHandler) completionHandler(pso, reflection, err);
        } copy];
    reinterpret_cast<void (*)(id, SEL, MTLRenderPipelineDescriptor *, MTLPipelineOption, void (^)(id<MTLRenderPipelineState>, MTLRenderPipelineReflection *, NSError *))>(orig)(self, _cmd, desc, opts, wrapped);
}

void mrx_registerPlanBDeviceIfNeeded(id<MTLDevice> device) {
    if (!device) return;
    Class cls = object_getClass(device);
    if (!cls) return;
    const uintptr_t ptr = reinterpret_cast<uintptr_t>(cls);
    {
        std::lock_guard<std::mutex> lock(swizzleMutex());
        if (swizzledDeviceClasses().count(ptr) != 0) return;
    }
    registerDeviceClass(device);
}

void registerDeviceClass(id<MTLDevice> device) {
    if (!device) return;
    captureDeviceMetadata(device);
    [[MRTXPackManager shared] ensureDeviceInitialized:device];
    Class cls = object_getClass(device);
    if (!cls) return;
    uintptr_t ptr = reinterpret_cast<uintptr_t>(cls);
    {
        std::lock_guard<std::mutex> lock(swizzleMutex());
        if (!swizzledDeviceClasses().insert(ptr).second) return;
    }
    swizzleInstanceMethod(cls, @selector(newCommandQueue), reinterpret_cast<IMP>(mrx_newCommandQueue));
    swizzleInstanceMethod(cls, @selector(newDepthStencilStateWithDescriptor:), reinterpret_cast<IMP>(mrx_newDepthState));
    swizzleInstanceMethod(cls, @selector(newCommandQueueWithMaxCommandBufferCount:), reinterpret_cast<IMP>(mrx_newCommandQueueMax));
    swizzleInstanceMethod(cls, @selector(newRenderPipelineStateWithDescriptor:error:), reinterpret_cast<IMP>(mrx_newRenderPipelineState));
    swizzleInstanceMethod(cls, @selector(newRenderPipelineStateWithDescriptor:options:reflection:error:), reinterpret_cast<IMP>(mrx_newRenderPipelineStateOpts));
    swizzleInstanceMethod(cls, @selector(newRenderPipelineStateWithDescriptor:completionHandler:), reinterpret_cast<IMP>(mrx_newRenderPipelineStateCompletion));
    swizzleInstanceMethod(cls, @selector(newRenderPipelineStateWithDescriptor:options:completionHandler:), reinterpret_cast<IMP>(mrx_newRenderPipelineStateOptsCompletion));
    NSLog(@"[MetalRTX] Swizzled MTLDevice class: %s", class_getName(cls));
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
    NSLog(@"[MetalRTX] Swizzled MTLCommandQueue class: %s", class_getName(cls));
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
    NSLog(@"[MetalRTX] Swizzled MTLCommandBuffer class: %s", class_getName(cls));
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
    swizzleInstanceMethod(cls, @selector(setViewport:), reinterpret_cast<IMP>(mrx_setViewport));
    swizzleInstanceMethod(cls, @selector(setViewports:count:), reinterpret_cast<IMP>(mrx_setViewports));
    swizzleInstanceMethod(cls, @selector(setScissorRect:), reinterpret_cast<IMP>(mrx_setScissorRect));
    swizzleInstanceMethod(cls, @selector(setScissorRects:count:), reinterpret_cast<IMP>(mrx_setScissorRects));
    swizzleInstanceMethod(cls, @selector(setRenderPipelineState:), reinterpret_cast<IMP>(mrx_setRenderPipelineState));
    swizzleInstanceMethod(cls, @selector(setDepthStencilState:), reinterpret_cast<IMP>(mrx_setDepthStencilState));
    swizzleInstanceMethod(cls, @selector(setFragmentSamplerState:atIndex:), reinterpret_cast<IMP>(mrx_setFragmentSampler));
    swizzleInstanceMethod(cls, @selector(setFragmentSamplerStates:withRange:), reinterpret_cast<IMP>(mrx_setFragmentSamplers));
    swizzleInstanceMethod(cls, @selector(setCullMode:), reinterpret_cast<IMP>(mrx_setCullMode));
    swizzleInstanceMethod(cls, @selector(setFrontFacingWinding:), reinterpret_cast<IMP>(mrx_setFrontFacingWinding));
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
    NSLog(@"[MetalRTX] Swizzled MTLRenderCommandEncoder class: %s", class_getName(cls));
}

// ---------------------------------------------------------------------------
// fishhook Replacement for MTLCreateSystemDefaultDevice
// ---------------------------------------------------------------------------

static id<MTLDevice> mrx_MTLCreateSystemDefaultDevice(void) {
    id<MTLDevice> (*fn)(void) = orig_MTLCreateSystemDefaultDevice;
    if (!fn) fn = reinterpret_cast<id<MTLDevice> (*)(void)>(dlsym(RTLD_NEXT, "MTLCreateSystemDefaultDevice"));
    if (!fn) return nil;
    id<MTLDevice> device = fn();
    if (device) mrx_registerPlanBDeviceIfNeeded(device);
    return device;
}

} // namespace

// ---------------------------------------------------------------------------
// Public C API & Constructor Entrypoint
// ---------------------------------------------------------------------------

static id<MTLDevice> getActiveMetalDevice(void) {
    return g_res ? g_res.device : nil;
}


extern "C" void MetalRTXNotifySettingsChanged(const char *reason) {
    snapshotReasonAtomic().store(reason ? reason : "settings_changed", std::memory_order_release);
    manualProbeRequested().store(true, std::memory_order_release);
}

extern "C" void MetalRTXRequestFrameDump(void) {
    snapshotReasonAtomic().store("manual_dump", std::memory_order_release);
    manualCaptureRequested().store(true, std::memory_order_release);
    manualProbeRequested().store(true, std::memory_order_release);
    vvProbeArmed().store(true, std::memory_order_release);
    vvBufDumpRequested().store(true, std::memory_order_release);
    g_vvProbeAutoArmed = true;
    MetalRTXMenuSetDumpStatus(@"Armed...");
    NSLog(@"[MetalRTX] Manual 1-frame dump + GPU probe + VV probe armed");
}

__attribute__((constructor))
static void MetalRTXInit(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        @autoreleasepool {
            g_ioQueue = dispatch_queue_create("com.metalrtx.runtime.io", DISPATCH_QUEUE_SERIAL);
            NSOperatingSystemVersion osv = [[NSProcessInfo processInfo] operatingSystemVersion];
            NSString *bundleId = [[NSBundle mainBundle] bundleIdentifier] ?: @"unknown";
            NSString *appVer = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"?";
            NSString *banner = [NSString stringWithFormat:
                @"=== MetalRTX v0.8.0 Session Log ===\n"
                @"Started: %@\n"
                @"Device:  %@\n"
                @"iOS:     %ld.%ld.%ld\n"
                @"App:     %@ (%@)\n",
                [NSDate date],
                deviceModelString(),
                (long)osv.majorVersion, (long)osv.minorVersion, (long)osv.patchVersion,
                bundleId, appVer];
            MRTXSessionLogReset(banner);

            MetalRTXMenuLoadSettings();
            int storedPlanBMode = (int)[[NSUserDefaults standardUserDefaults] integerForKey:@"com.metalrtx.planBMode"];
            if (storedPlanBMode < 0 || storedPlanBMode > 3) storedPlanBMode = 0;
            planBModeAtomic().store(storedPlanBMode, std::memory_order_relaxed);
            registerCAMetalLayer();

            // Bootstrap Documents/MetalRTX/packs/ and auto-install reference pack off the dyld constructor thread.
            dispatch_async(g_ioQueue, ^{
                @autoreleasepool {
                    [[MRTXPackManager shared] bootstrapAndScan];
                    id<MTLDevice> d = getActiveMetalDevice();
                    if (d) [[MRTXPackManager shared] ensureDeviceInitialized:d];
                }
            });

            struct rebinding rebs[1] = {
                {
                    "MTLCreateSystemDefaultDevice",
                    reinterpret_cast<void *>(mrx_MTLCreateSystemDefaultDevice),
                    reinterpret_cast<void **>(&orig_MTLCreateSystemDefaultDevice)
                }
            };
            int rc = rebind_symbols(rebs, 1);
            NSLog(@"[MetalRTX v0.8.0] initialized (fishhook rc=%d)", rc);

            MetalRTXMenuInstallWithRetry(15, MetalRTXRequestFrameDump, getActiveMetalDevice);
        }
    });
}
