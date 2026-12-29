#include "../Sources/MetalRTX/MetalRTXPlanBMath.h"
#include "../Sources/MetalRTX/MetalRTXPlanBPipeline.h"
#include "../Sources/MetalRTX/MetalRTXShaders.h"
#include <cassert>
#include <cstdio>

using namespace planb;

int main() {
    TemporalHistory h;
    float p[16]{}, m[16]{}, eye[4]{36.0707f,48.62f,-155.2367f,1.f};
    p[5] = .56f;
    m[0] = 1.f;
    assert(!h.matches(5, 10, 1770, 1230, 1));
    h.publish(5, 10, 1770, 1230, 1, p, m, eye, 192.f);
    eye[0] += 2;
    p[5] = .47f;
    m[0] = .75f;
    assert(h.matches(5, 11, 1770, 1230, 1));
    assert(h.camera[0] != eye[0] && h.projection[5] == .56f && h.modelView[0] == 1.f);
    assert(!h.matches(5, 12, 1770, 1230, 1)); // skipped composite
    assert(!h.matches(6, 11, 1770, 1230, 1));
    assert(!h.matches(5, 11, 2360, 1640, 1));
    assert(!h.matches(5, 11, 1770, 1230, 2));
    const uint32_t c2 = 1u << 2;
    assert(startOnB(c2, c2, c2, c2) && !startOnB(c2, c2, 0, c2));
    assert(cloudPlane(192, 48, 160) == 240);
    assert(cloudPlane(240, 64, 144) == 240);
    assert(cloudPlane(240, 64, -16) == 240);

    metalrtx::MRTXShadowUniforms s{};
    const float sun[3] = {.1f,.8f,.5f};
    makeOrthoShadowMatrices(sun, 128, s);
    snapShadowToTexels(s, eye, 1024);
    auto previous = s;
    snapShadowToTexels(s, eye, 1024);
    assert(std::memcmp(&s, &previous, sizeof(s)) == 0);
    float center[3] = {12, 5, 8};
    assert(visibleCaster(Route::Solid, false, center, s));
    assert(visibleCaster(Route::Cutout, true, center, s));
    assert(!visibleCaster(Route::Cutout, false, center, s));
    for (auto route : {Route::Actor, Route::Overlay, Route::Water, Route::Weather, Route::CutoutSprite})
        assert(!visibleCaster(route, true, center, s));
    center[0] = 550;
    assert(!visibleCaster(Route::Solid, true, center, s));

    uint32_t out = 0;
    assert(vertexIndex(3, -2, 2, out) && out == 1);
    assert(!vertexIndex(0, -1, 2, out));
    assert(!vertexIndex(UINT32_MAX, 1, 4, out));
    assert(!vertexIndex(4, 0, 4, out));
    float water[][3] = {{0, 4.875f, 0}, {1, 4.875f, 0}, {0, 4.875f, 1}};
    float local[] = {.5f, 4.75f, .25f}, y;
    assert(surfaceAboveEye(local, water, true, y) && y == 4.875f);
    local[1] = 4.875f;
    assert(!surfaceAboveEye(local, water, true, y));
    local[1] = 3;
    local[0] = 1;
    assert(!surfaceAboveEye(local, water, true, y));
    local[0] = .5f;
    for (auto &pt : water) pt[1] = 5;
    assert(!surfaceAboveEye(local, water, true, y)); // full-height translucent cube
    assert(surfaceAboveEye(local, water, false, y) && y == 5); // intervening opaque ceiling
    float block, sky;
    planBDecodeLightmapUV(12.f/65535, 3.f/65535, block, sky);
    assert(std::abs(block-.8f)<1e-5f && std::abs(sky-.2f)<1e-5f);
    assert(depthSource("depthtex1",Stage::Composite)==DepthSource::Opaque);
    assert(depthSource("depthtex0",Stage::Composite)==DepthSource::Synced);
    std::puts("History, shadow volume, vertex bounds, cloud and fluid tests passed");
}
