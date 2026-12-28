#include "../Sources/MetalRTX/MetalRTXPlanBPipeline.h"
#include "../Sources/MetalRTX/MetalRTXPlanBMath.h"
#include "../Sources/MetalRTX/MetalRTXPlanBClassifier.h"
#include "../Sources/MetalRTX/MetalRTXShaders.h"
#include <cassert>
#include <cstdio>
#include <limits>

using namespace planb;
using namespace metalrtx;

static_assert(sizeof(PostProcessUniforms) == 48);
static_assert(sizeof(MRTXFrameUniforms) == 368);
static_assert(sizeof(MRTXExtendedUniforms) == 592);
static_assert(sizeof(MRTXSynthGBufferUniforms) == 64);
static_assert(sizeof(MRTXShadowUniforms) == 256);
static_assert(sizeof(PlanBDrawUniforms) == 64);
static_assert(sizeof(PlanBGBufferUniforms) == 32);

int main() {
    assert(planBMatchesStream(20, 15, 19, 12, 19, 16));
    assert(!planBMatchesStream(20, 7, 19, 12, 19, 16));
    assert(!planBMatchesStream(20, 15, 19, 16, 19, 12));
    assert(!planBMatchesStream(24, 15, 19, 12, 19, 16));
    assert(planBClassifyPassKind(false, 1) == 0);
    assert(planBClassifyPassKind(false, 2) == 1);
    assert(planBClassifyPassKind(true, 2) == 1);
    assert(planBClassifyPassKind(false, 9) == 2);

    const auto uv = [](unsigned raw) { return (raw & 32767u) / 32768.0f; };
    assert(uv(0) == uv(32768) && uv(16384) == uv(49152));
    assert(uv(65535) < 1 && uv(65535) == uv(32767));
    assert((uv(512) - uv(0)) * 1024 == 16);
    float bl, sl;
    planBDecodeLightmapUV(7.f / 65535.f, 15.f / 65535.f, bl, sl);
    assert(std::abs(bl * 240 - 112) < 0.001 && std::abs(sl - 1) < 0.001);
    planBDecodeLightmapUV(0, 16.f / 65535.f, bl, sl);
    assert(bl == 0 && std::abs(sl * 240 - 16) < 0.001);
    const float back[] = {0,0,-1}, position[] = {0,0,-4};
    float n[3];
    planBOrientViewNormal(back, position, n);
    assert(n[2] > 0.999f && std::abs(n[1]) < 0.001f);
    const float sun[] = {6.27f,46.38f,88.37f};
    assert((n[0]*sun[0] + n[1]*sun[1] + n[2]*sun[2]) / 100.f > .88f);
    assert(validCamera(position));
    const float nan[] = {0, std::numeric_limits<float>::quiet_NaN(), 0};
    assert(!validCamera(nan));
    assert(shadowRadius(256) == 256 && shadowRadius(0) == 128);

    assert(parseSlot("colortex15_deferred") == 15 && parseSlot("gaux4") == 7);
    assert(parseSlot("colortex") == -1 && parseSlot("colortex16") == -1);
    assert(parseSlot("colortexgarbage") == -1 && parseSlot("depthtex0") == -1);
    assert(usesAttachmentList(1, 4) && usesAttachmentList(2, 0));
    assert(!usesAttachmentList(1, 0) && !usesAttachmentList(0, 0));
    constexpr unsigned keep = slotBit(2) | slotBit(5) | slotBit(9);
    static_assert(keep == 0x224 && slotBit(16) == 0 && slotBit(-1) == 0);
    static_assert(persistentSlots(0x3ff, keep, 0) == keep);
    static_assert(persistentSlots(0x3ff, keep, 4) == (keep & ~4u));
    static_assert(flipsAfterPass(0x21, 0x200, 0x20) == 0x201);
    static_assert(startOnB(4, keep, keep, 4));
    static_assert(!startOnB(4, keep, 0, 4));
    static_assert(!startOnB(1, keep, keep, 1));
    static_assert(canReuseHistory(8,8,1534,1066,1534,1066,0,0));
    static_assert(!canReuseHistory(8,8,1770,1230,1534,1066,0,0));
    static_assert(!canReuseHistory(9,8,1534,1066,1534,1066,0,0));
    static_assert(!canReuseHistory(8,8,1534,1066,1534,1066,0,1));
    static_assert(depthSource("depthtex0", Stage::Deferred) == DepthSource::Replay);
    static_assert(depthSource("depthtex0", Stage::Composite) == DepthSource::Synced);
    static_assert(depthSource("depthtex1", Stage::Composite) == DepthSource::Opaque);
    static_assert(depthSource("depthtex2", Stage::Composite) == DepthSource::Opaque);
    static_assert(depthSource("gdepthtex", Stage::Composite) == DepthSource::Synced);

    float before[] = {.124f, .082f, .051f, .985f};
    float after[] = {.124f*.124f, .082f*.082f, .051f*.051f, .985f};
    assert(std::abs(luma(before) - .088691f) < .00001f);
    TransferErrors err{};
    err.add(before, after);
    before[3] = 1;
    err.add(before, before);
    assert(err.count == 3 && err.square < 1e-7 && err.same > .2 && err.srgb > err.square);
    std::string shader = "#include <metal_stdlib>\n_mrtx_tex_gtexture.sample(shared, uv, bias(b));"
                         "_mrtx_tex_lightmap.sample(shared, lm); _mrtx_tex_gtexture.read(pt);";
    assert(isolateAtlasSampler(shader) == 1 && isolateAtlasSampler(shader) == 0);
    assert(shader.find("sample(mrtx_planb_atlas_sampler, uv, bias(b))") != std::string::npos);
    assert(shader.find("lightmap.sample(shared, lm)") != std::string::npos);
    std::puts("PLANB_PIPELINE_TESTS_PASS");
}
