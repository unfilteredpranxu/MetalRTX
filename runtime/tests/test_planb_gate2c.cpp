#include "../Sources/MetalRTX/MetalRTXPlanBPipeline.h"
#include "../Sources/MetalRTX/MetalRTXPlanBMath.h"
#include "../Sources/MetalRTX/MetalRTXShaders.h"
#include <cassert>
#include <cmath>
#include <cstdio>
#include <cstring>

using namespace planb;
using namespace metalrtx;

// Decode one unsigned 5-bit exponent channel of an R11G11B10 float.
static float component(unsigned bits, unsigned mantissaBits) {
    unsigned exponent = bits >> mantissaBits;
    unsigned fraction = bits & ((1u << mantissaBits) - 1);
    if (exponent == 31) return fraction ? NAN : INFINITY;
    const float f = std::ldexp(float(fraction), -int(mantissaBits));
    return exponent ? std::ldexp(1.f + f, int(exponent)-15) : std::ldexp(f, -14);
}

static unsigned encode(float f, unsigned m) {
    assert(f >= 0 && f <= 2 && std::isfinite(f));
    if (!f) return 0;
    int e;
    float fraction = std::frexp(f, &e);
    if (e < -13) return unsigned(std::nearbyint(std::ldexp(f, 14 + int(m))));
    return (unsigned(e + 14) << m) + unsigned(std::nearbyint(std::ldexp(fraction*2-1, int(m))));
}

static void colors() {
    // Old incompatible store: the two low half channels are read as three
    // packed unsigned floats. Finite half inputs can yield NaN or 62976.
    assert(std::isnan(component(0x37ff & 2047, 6)));
    assert(component(0x37bb & 2047, 6) == 62976.f);
    assert(component(0x3400 >> 6, 5) < 0.005f);
    constexpr auto mixed = mrtKey(92,70,115,70);
    static_assert(mixed != mrtKey(115,115,115,115));
    static_assert(mixed != mrtKey(70,92,115,70));
    static_assert(mixed != mrtKey(92,70,115,115));
    assert(std::strstr(kPostProcessMSL,"float3 shadedCol = cleanCol * shadowGain;"));
    assert(std::strstr(kPlanBGBufferMSL,"float3 albedoRGB = matSample.rgb * in.v_color0.rgb;"));
    // All 256 byte levels of Bedrock scene and atlas, every vertex tint,
    // and both endpoints of the affine shadow and emissive interpolations.
    for (bool sky : {false,true}) {
        for (unsigned i=0; i<256; ++i) for (unsigned j=0; j<256; ++j) {
            const float c = i/255.f, tint = j/255.f;
            const float shadow = sky ? 1.f : .35f + .65f*tint;
            for (float emission : {0.f,1.f}) {
                const float synth = c * (1.f + (.76f + .24f*shadow - 1.f)*(1.f-emission));
                const float replay = sky ? synth : c*tint;
                for (float value : {synth,replay}) {
                    const unsigned rgb = encode(value,6) | encode(value,6)<<11 | encode(value,5)<<22;
                    for (float out : {component(rgb&2047,6),component((rgb>>11)&2047,6),component(rgb>>22,5)})
                        assert(std::isfinite(out) && out >= 0 && out <= 2 && std::abs(out-value) <= .008f);
                }
            }
        }
    }
}

static void normalsAndSun() {
    const float pos[3] = {82.20f,54.12f,17.74f};
    float dir[3];
    assert(unitSun(pos,dir));
    const float len = std::hypot(pos[0],pos[1],pos[2]);
    for (int i=0;i<3;++i) assert(std::abs(dir[i]-pos[i]/len) < 1.e-6f);
    const float sky[3] = {0,0,1}, floor[3] = {0,-1,0}, wall[3] = {-1,0,0};
    const float eye[3] = {-4,-2,-1};
    float a[3], b[3];
    planBOrientViewNormal(floor,eye,a);
    planBOrientViewNormal(wall,eye,b);
    assert(a[1] > .99f && b[0] > .99f && sky[2] > .99f);
    assert(a[0]*.5f+.5f != b[0]*.5f+.5f && a[2] != sky[2]);
    assert(std::strstr(kPostProcessMSL,"cross(dy, dx)"));
    assert(std::strstr(kPlanBGBufferMSL,"cross(dfdy(in.v_viewPos), dfdx(in.v_viewPos))"));
    assert(std::strstr(kPlanBRenderChunkMSL,"u.sunDirView.xyz"));
}

static void shadowCamera() {
    using metalrtx::MRTXShadowUniforms;
    auto inversePair = [](const float *a, const float *b) {
        for (int r = 0; r < 4; ++r) for (int c = 0; c < 4; ++c) {
            float sum = 0;
            for (int k = 0; k < 4; ++k) sum += a[4*k+r] * b[4*c+k];
            assert(std::fabs(sum - float(r == c)) < 1e-5f);
        }
    };
    const float directions[][3] = {{0,1,0}, {0,-1,0}, {1,0,0}, {0.3f,0.8f,-0.6f}};
    for (auto &dir : directions) {
        MRTXShadowUniforms sh{};
        makeOrthoShadowMatrices(dir, 192.f, sh);
        inversePair(sh.shadowModelView, sh.shadowModelViewInverse);
        inversePair(sh.shadowProjection, sh.shadowProjectionInverse);
        assert(sh.shadowModelView[6] >= 0);
        assert(sh.shadowProjection[0] * 192.f == 1.f);
        assert(sh.shadowProjection[5] * -192.f == -1.f);
        assert(sh.shadowProjection[10] * 256.f == -1.f);
    }
    static_assert(!useCasterMaps(false, 80, true));
    static_assert(!useCasterMaps(true, 0, true));
    static_assert(!useCasterMaps(true, 10, false));
    static_assert(useCasterMaps(true, 10, true));
}

int main() {
    shadowCamera();
    constexpr LayerIDs packIDs{21, 96, 145};
    static_assert(layerMaterial(2, packIDs) == 21 && isShadowCaster(2));
    static_assert(layerMaterial(3, packIDs) == 96 && isShadowCaster(3));
    static_assert(layerMaterial(10, packIDs) == 145 && !isShadowCaster(10));
    static_assert(layerMaterial(7, packIDs) == -1 && !isShadowCaster(7));
    static_assert(layerMaterial(3, {-1, -1, -1}) == -1);
    assert(planBClassifyPassKind(true, 1) == 2);
    assert(planBClassifyPassKind(false, 2) == 0);
    assert(planBClassifyPassKind(false, 9) == 2);
    static_assert(drawProgram(0,true,true,true)==DrawProgram::Terrain);
    static_assert(drawProgram(1,true,true,true)==DrawProgram::Cutout);
    static_assert(drawProgram(2,true,true,true)==DrawProgram::Water);
    static_assert(drawProgram(1,true,false,true)==DrawProgram::Terrain);
    static_assert(drawProgram(2,false,true,true)==DrawProgram::Missing);
    for (auto name : {"shadow", "watershadow", "shadowtex0","shadowtex1","shadowtex0hw","shadowtex1hw"})
        assert(shadowInput(name) == ShadowInput::Depth);
    for (auto name : {"shadowcolor","shadowcolor0","shadowcolor1","watershadowcolor"})
        assert(shadowInput(name) == ShadowInput::Color);
    static_assert(shadowInput("depthtex0")==ShadowInput::None);
    static_assert(validShadowSize(2048,2048,2048) && !validShadowSize(1,1,2048));
    static_assert(!validShadowSize(2048,1024,2048) && !validShadowSize(0,0,0));
    colors();
    normalsAndSun();
    std::puts("PLANB_GATE2C_TESTS_PASS");
}
