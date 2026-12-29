#include "../Sources/MetalRTX/MetalRTXPlanBClassifier.h"
#include "../Sources/MetalRTX/MetalRTXPlanBMath.h"
#include "../Sources/MetalRTX/MetalRTXPlanBPipeline.h"
#include "../Sources/MetalRTX/MetalRTXShaders.h"
#include <cassert>
#include <cstdio>

static bool closeEnough(float a, float b) { return std::fabs(a - b) < 0.002f; }

static void layers() {
    constexpr planb::LayerIDs ids{25099,10500,20000};
    for (bool blend : {false, true}) {
        auto solid = planBLayerNumber(planBClassifyPassKind(blend, 2));
        auto cut = planBLayerNumber(planBClassifyPassKind(blend, 3));
        auto water = planBLayerNumber(planBClassifyPassKind(blend, 9));
        assert(solid == 2 && cut == 3 && water == 10);
        assert(planb::layerMaterial(solid, ids) == ids.solid && planb::isShadowCaster(solid));
        assert(planb::layerMaterial(cut, ids) == ids.cutout && planb::isShadowCaster(cut));
        assert(!planb::isShadowCaster(water));
    }
}

static void actors() {
    PlanBAttribute a[] = {{9,16,1}, {13,20,1}, {12,12,1}, {27,0,1}, {19,8,1}};
    assert(planBActorStream(5,24,a) && !planBActorStream(5,20,a));
    a[1].buffer = 2;
    assert(!planBActorStream(5,24,a));
    static_assert(planb::isShadowCaster(4) && planb::isShadowCaster(5));
    // Synthetic vertex in the captured layout. VB1 itself is absent from the dump.
    const unsigned char bytes[] = {0,60,0,64,0,66,0,60, 0,128,255,255, 129,0,127,0,
                                    253,101,54,255, 3,0,0,0};
    PlanBActorVertex v{};
    std::memcpy(&v, bytes, sizeof(v));
    assert(v.position[2] == 0x4200 && v.uv[0] == 32768 && v.uv[1] == 65535);
    assert(v.normal[0] == -127 && v.color[1] == 101 && v.indices[0] == 3);
    float block[376] = {};
    float *pose = block + kActorPose / 4;
    pose[0] = pose[5] = pose[10] = pose[15] = 1;
    pose[13] = 12;
    assert(planBActorPoseCount(block, sizeof(block)) == 1);
    assert(!planBActorPoseCount(block, kActorPose + 63));
    // Actual P04 and P05 clip-space translations and P03 projection.
    float gl[] = {.3241045f,0,0,0, 0,.4663077f,0,0, 0,0,-1.00002f,-1, 0,0,-.0500005f,0};
    float inv[16], mvp[16] = {}, forward[16], mv[16];
    assert(planBInvertMat4(gl, inv));
    for (bool cow : {false,true}) {
        mvp[12] = cow ? -2.511942f : -.005745935f;
        mvp[13] = cow ? -7.952542f : 8.744358f;
        mvp[14] = cow ? -25.50468f : 14.74437f;
        mvp[15] = cow ? -25.47943f : 14.76922f;
        assert(planBActorMatrices(mvp, inv, false, forward, mv));
        assert(closeEnough(mv[14], -mvp[15]) && closeEnough(mv[13]*gl[5], mvp[13]));
        mvp[14] = mvp[15] - mvp[14];
        assert(planBActorMatrices(mvp, inv, true, forward, mv));
        assert(closeEnough(2*forward[14] - forward[15], gl[10]*mv[14]+gl[14]));
    }
}

static void camera() {
    float view[] = {.2220619f,.8639256f,-.4520191f,0, -1.341105e-7f,.4635938f,.8860481f,0,
                    .9750327f,-.1967576f,.1029466f,0, 0,0,0,1};
    float inv[16], cam[3], anchor[] = {12,68,2};
    assert(planBInvertMat4(view, inv));
    view[12] = -28.36132f; view[13] = 14.57617f; view[14] = -31.14449f;
    assert(planBSectionCamera(view, inv, anchor, cam));
    assert(closeEnough(cam[0],11.627f) && closeEnough(cam[1],68.838f) && closeEnough(cam[2],1.727f));
    // Selecting another section must not move the camera.
    view[12] = -4.266247f; view[13] = -19.36569f; view[14] = -13.38559f;
    assert(planBSectionCamera(view, inv, cam, cam));
    assert(closeEnough(cam[0],11.627f) && closeEnough(cam[1],68.838f) && closeEnough(cam[2],1.727f));
    float identity[] = {1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1};
    cam[0] = 15.9f; cam[1] = -16.1f;
    identity[12] = -.2f; identity[13] = 15.8f;
    assert(planBSectionCamera(identity, identity, cam, cam));
    assert(closeEnough(cam[0],16.2f) && closeEnough(cam[1],-15.8f));
    float stars[] = {-.3442729f,.8098618f,0,0,-.8098618f,-.3442729f,0,0,0,0,.88f,0,0,0,0,1};
    float ticks, sun[3];
    assert(planBStarTime(stars, ticks));
    planBSunWorld(planBSunAngle(ticks), 0, sun);
    assert(closeEnough(sun[0], -77.30983f/84) && closeEnough(sun[1], -32.85103f/84));
    stars[12] = 1;
    assert(!planBStarTime(stars, ticks));
    metalrtx::MRTXShadowUniforms s{};
    planb::makeOrthoShadowMatrices(sun, 256, s);
    planb::snapShadowToTexels(s, cam, 2048);
    for (int r=0; r<2; ++r) {
        float projected = -s.shadowModelView[12+r];
        for (int c=0; c<3; ++c) projected += s.shadowModelView[c*4+r]*cam[c];
        assert(closeEnough(projected*4, std::round(projected*4)));
    }
    for (int r=0; r<3; ++r) {
        float x = s.shadowModelView[12+r];
        for (int c=0; c<3; ++c) x += s.shadowModelView[c*4+r]*s.shadowModelViewInverse[12+c];
        assert(closeEnough(x,0));
    }
}

int main() {
    assert(planb::baseLevelPostReads("texture2d<float> _mrtx_tex_colortex0 [[texture(0)]]; "
                                      "_mrtx_tex_colortex0.sample(_mrtx_lin_samp, in.uv)"));
    assert(planb::baseLevelPostReads("_mrtx_tex_colortex11.sample(s, f(st), level(0.0))"));
    assert(!planb::baseLevelPostReads("_mrtx_tex_colortex0.sample(s, f(st), level(2.0))"));
    assert(!planb::baseLevelPostReads("_mrtx_tex_colortex0.sample(_mrtx_lin_samp, in.uv * 2)"));
    layers();
    actors();
    camera();
    static_assert(planb::snapshotMask(0x11,0x03) == 1);
    static_assert(planb::snapshotMask(0x10,0x03) == 0);
    static_assert(planb::snapshotOnB(false) && !planb::snapshotOnB(true));
    std::puts("PLANB_GATE3_TESTS_PASS");
}
