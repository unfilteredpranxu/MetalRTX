#include "../Sources/MetalRTX/MetalRTXPlanBClassifier.h"
#include "../Sources/MetalRTX/MetalRTXPlanBMath.h"
#include <cassert>
#include <cmath>
#include <cstdio>
#include <map>

using namespace planb;
struct Batch { unsigned repeats; Draw draw; };
#include "dec29.inc"

static std::map<Route,unsigned> replay(bool selection, uint64_t salt) {
    ChunkPipelines pipelines;
    std::map<Route,unsigned> count;
    for (const Batch &b : world) {
        Draw d = b.draw;
        if (!selection && !d.triangle) continue;
        d.pipeline ^= salt;
        for (unsigned i=0;i<b.repeats;++i) {
            const auto route = classify(d,pipelines);
            if (!d.triangle) { assert(route==Route::Ignore); continue; }
            assert(route != Route::Ignore);
            ++count[route];
        }
    }
    assert(count[Route::Solid]==132 && count[Route::Cutout]==29);
    assert(count[Route::Cutout]+count[Route::CutoutSprite]==30);
    assert(count[Route::Actor]==9 && count[Route::Water]==47);
    assert(count[Route::Background]==1 && count[Route::Clouds]==2 && count[Route::Sky]==1);
    assert(count[Route::Moon]==1 && count[Route::Weather]==20 && count[Route::Overlay]==2);
    return count;
}

static void orbit() {
    float ticks, prefix;
    assert(planBDiscTime(moonVB,52,camera,true,ticks));
    assert(planBDiscTime(moonVB,32,camera,true,prefix));
    assert(std::fabs(ticks-20388.50f)<.01f && std::fabs(ticks-prefix)<.01f);
    assert(std::fabs(planBSunAngle(ticks)-.8676115f)<1.e-5f);
    float worldSun[3], sun[3], moon[3], shadow[3];
    planBSunWorld(planBSunAngle(ticks),0,worldSun);
    planBCelestialView(worldSun,camera,sun,moon,shadow);
    for (int k=0;k<3;++k) {
        assert(std::fabs(moon[k]-100.f*moonVB[28+k]/84.f)<.01f);
        assert(shadow[k]==moon[k] && sun[k]==-moon[k]);
    }
    assert(!planBDiscTime(moonVB,31,camera,true,ticks));
    const float identity[] = {1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1};
    for (float tick : {1000.f,6000.f,12000.f,13000.f,18000.f,23999.f}) {
        const float angle = planBSunAngle(tick);
        planBSunWorld(angle,0.f,worldSun);
        const bool lunar = worldSun[1]<0;
        float vb[52] = {};
        vb[31]=vb[51]=1;
        for (int i=0;i<3;++i) {
            const float axis = lunar ? -worldSun[i] : worldSun[i];
            vb[20+i] = 28*axis;
            vb[28+i] = vb[48+i] = 84*axis;
        }
        assert(planBDiscTime(vb,52,identity,lunar,ticks));
        assert(std::fabs(ticks-tick)<.01f);
        assert(std::fabs(planBSunAngle(ticks)-angle)<1.e-5f);
        planBCelestialView(worldSun,identity,sun,moon,shadow);
        for (int i=0;i<3;++i) {
            assert(std::fabs(shadow[i]-100*vb[20+i]/28)<.001f);
            assert(sun[i]==-moon[i]);
        }
        // A command can make the last GPU sample stale on the very next frame.
        auto now = planBSelectTime(ticks,lunar?"moon":"sun",-1,lunar?.70f:.04f,lunar?.98f:.2f,6000);
        assert(now.ticks==ticks);
    }
    assert(planBSelectTime(-1,nullptr,13000,.51f,.86f,6000).ticks==13000);
    assert(planBSelectTime(-1,nullptr,-1,.04572f,.2f,6000).ticks==18000);
    assert(planBSelectTime(-1,nullptr,-1,.67338f,.984f,18000).ticks==6000);
    assert(planBSelectTime(-1,nullptr,-1,-1,-1,1000).ticks==1000);
}

static void projection() {
    float metal[] = {.393f,0,0,0, 0,.566f,0,0, 0,0,-1.00001f,-1, 0,0,-.025000248f,0};
    float gl[16], inv[16], previous[16];
    planBConvertMetalProjToGL(metal,gl);
    assert(planBInvertMat4(gl,inv));
    std::memcpy(previous,gl,sizeof(gl));
    planBPostProjection(gl,inv,previous);
    for (float v : {.125f,.875f}) {
        for (float depth : {.25f,.95f,1.f}) {
            const float z = 2*depth-1, w = inv[11]*z+inv[15];
            const float y = inv[5]*(2*v-1)/w;
            assert(w>0 && (v<.5f ? y>0 : y<0)); // level up = (0,1,0)
            assert(std::fabs((gl[5]*y*w+1)*.5f-v)<1e-5f);
            assert(gl[5]==previous[5]);
        }
    }
}

static void localLight() {
    float section[] = {1,0,0,0,0,1,0,0,0,0,1,0,-4,-6,-10,1};
    float actor[] = {2,-1,-3}, local[3];
    assert(planBSectionPoint(section,actor,local)==0);
    assert(local[0]==6 && local[1]==5 && local[2]==7);
    actor[0] = 20;
    assert(planBSectionPoint(section,actor,local)==64);
}

int main() {
    auto count = replay(true,0);
    assert(count==replay(false,0x17352));
    float rain=0, wet=0;
    const float target = count[Route::Weather] ? 1.f : 0.f;
    rain=planBApproachWeather(rain,target,2,.04f);
    wet=planBApproachWeather(wet,target,.45f,.04f);
    assert(rain>wet && wet>0 && rain<1);
    for (int i=0;i<1500;++i) {
        rain=planBApproachWeather(rain,0,2,.04f);
        wet=planBApproachWeather(wet,0,.2f,.04f);
    }
    assert(rain==0 && wet==0);
    orbit();
    projection();
    localLight();
    std::puts("PLANB_DEC29_TESTS_PASS");
}
