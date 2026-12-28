#include "../Sources/MetalRTX/MetalRTXPlanBMath.h"
#include <cassert>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <limits>

static void setIdentity(float m[16]) {
    std::memset(m, 0, sizeof(float) * 16);
    m[0] = m[5] = m[10] = m[15] = 1.0f;
}

static void mulMat4(const float a[16], const float b[16], float out[16]) {
    float tmp[16];
    for (int c = 0; c < 4; ++c) {
        for (int r = 0; r < 4; ++r) {
            float acc = 0.0f;
            for (int k = 0; k < 4; ++k) acc += a[k * 4 + r] * b[c * 4 + k];
            tmp[c * 4 + r] = acc;
        }
    }
    std::memcpy(out, tmp, sizeof(tmp));
}

static void makeMetalStdZPersp(float fovYDeg, float aspect, float n, float f, float out[16]) {
    std::memset(out, 0, sizeof(float) * 16);
    const float rad = fovYDeg * (3.14159265358979323846f / 180.0f);
    const float s = 1.0f / std::tan(rad * 0.5f);
    out[0] = s / aspect;
    out[5] = s;
    out[10] = f / (n - f);
    out[11] = -1.0f;
    out[14] = (f * n) / (n - f);
}

static void makeMetalRevZInfPersp(float fovYDeg, float aspect, float n, float out[16]) {
    std::memset(out, 0, sizeof(float) * 16);
    const float rad = fovYDeg * (3.14159265358979323846f / 180.0f);
    const float s = 1.0f / std::tan(rad * 0.5f);
    out[0] = s / aspect;
    out[5] = s;
    out[10] = 0.0f;
    out[11] = -1.0f;
    out[14] = n;
}

static void makeRotXYZ(float rx, float ry, float rz, float out[16]) {
    const float cx = std::cos(rx), sx = std::sin(rx);
    const float cy = std::cos(ry), sy = std::sin(ry);
    const float cz = std::cos(rz), sz = std::sin(rz);
    float mx[16], my[16], mz[16], tmp[16];
    setIdentity(mx); mx[5] = cx; mx[6] = sx; mx[9] = -sx; mx[10] = cx;
    setIdentity(my); my[0] = cy; my[2] = -sy; my[8] = sy; my[10] = cy;
    setIdentity(mz); mz[0] = cz; mz[1] = sz; mz[4] = -sz; mz[5] = cz;
    mulMat4(my, mx, tmp);
    mulMat4(mz, tmp, out);
}

static float maxIdentityErr(const float a[16], const float b[16]) {
    float p[16];
    mulMat4(a, b, p);
    float err = 0.0f;
    for (int c = 0; c < 4; ++c) {
        for (int r = 0; r < 4; ++r) {
            const float target = (r == c) ? 1.0f : 0.0f;
            err = std::max(err, std::fabs(p[c * 4 + r] - target));
        }
    }
    return err;
}

static void writeBuf(float buf[kPlanBVertMinFloats],
                     const float uView[16],
                     const float uMVP[16],
                     const float uMV[16]) {
    std::memset(buf, 0, kPlanBVertMinBytes);
    std::memcpy(buf + (kPlanBVertOffView / sizeof(float)), uView, 64);
    std::memcpy(buf + (kPlanBVertOffMVP / sizeof(float)), uMVP, 64);
    std::memcpy(buf + (kPlanBVertOffMV / sizeof(float)), uMV, 64);
}

int main() {
    assert(std::fabs(planBSunAngle(6000.f) - 0.25f) < 1e-6f);
    assert(std::fabs(planBSunAngle(18000.f) - 0.75f) < 1e-6f);
    assert(std::fabs(planBSunAngle(12785.f) - 0.5f) < 0.001f);
    float noon[3];
    planBSunWorld(0.25f, 0.f, noon);
    assert(std::fabs(noon[0]) < 1e-6f && noon[1] > 0.9999f && noon[2] == 0.f);
    planBSunWorld(0.25f, 30.f, noon);
    assert(std::fabs(noon[1] - 0.8660254f) < 1e-5f && std::fabs(noon[2] + 0.5f) < 1e-5f);

    // Captured near and finite far, with both native depth conventions.
    for (bool reversed : { false, true }) {
        float metal[16] = {};
        metal[0] = 0.393f;
        metal[5] = 0.566f;
        metal[10] = reversed ? 0.000010f : -1.000010f;
        metal[11] = -1.0f;
        metal[14] = reversed ? 0.025000248f : -0.025000248f;
        float gl[16], inverse[16], previous[16];
        planBConvertMetalProjToGL(metal, gl);
        float n, f;
        planBExtractNearFarFromGLProj(gl, n, f);
        assert(std::fabs(n - 0.025f) < 1e-6f && f > 2400.f && f < 2600.f);
        assert(planBInvertMat4(gl, inverse));
        std::memcpy(previous, gl, sizeof(gl));
        planBPostProjection(gl, inverse, previous);
        assert(gl[5] < 0 && previous[5] == gl[5] && -inverse[5] > 0);
        assert(std::fabs(gl[5] * inverse[5] - 1.f) < 1e-6f);
        for (float distance : { 0.025f, 1.f, 16.f, 128.f }) {
            float nativeDepth = metal[14] / distance - metal[10];
            float ndc = 2.f * (reversed ? 1.f - nativeDepth : nativeDepth) - 1.f;
            float recovered = 1.f / (inverse[11] * ndc + inverse[15]);
            assert(std::fabs(recovered / distance - 1.f) < 0.001f);
        }
    }

    // 1. Exact 4x4 matrix inverse:
    //    - Double-precision inverse with large translation (789.0) holds to < 1e-12.
    //    - Float32 inverse round-trip holds to < 1e-5f for both M*inv(M) and inv(M)*M.
    float rot[16], invRot[16];
    makeRotXYZ(0.35f, -0.92f, 0.14f, rot);
    rot[12] = 123.4f;
    rot[13] = -45.6f;
    rot[14] = 789.0f;
    double rotD[16], invRotD[16], prodD[16];
    for (int i = 0; i < 16; ++i) rotD[i] = static_cast<double>(rot[i]);
    assert(planBInvertMat4Double(rotD, invRotD));
    planBMat4MulDouble(invRotD, rotD, prodD);
    double maxDErr = 0.0;
    for (int c = 0; c < 4; ++c) {
        for (int r = 0; r < 4; ++r) {
            maxDErr = std::max(maxDErr, std::fabs(prodD[c * 4 + r] - ((r == c) ? 1.0 : 0.0)));
        }
    }
    assert(maxDErr < 1e-12);

    rot[12] = 12.34f;
    rot[13] = -4.56f;
    rot[14] = 7.89f;
    assert(planBInvertMat4(rot, invRot));
    assert(maxIdentityErr(rot, invRot) < 1e-5f);
    assert(maxIdentityErr(invRot, rot) < 1e-5f);

    float pMetal[16], pMetalInv[16];
    makeMetalStdZPersp(70.0f, 2360.0f / 1640.0f, 0.025f, 512.0f, pMetal);
    assert(planBInvertMat4(pMetal, pMetalInv));
    assert(maxIdentityErr(pMetal, pMetalInv) < 1e-4f);

    // 2. Recover P_gl from MVP = P_metal * MV with large chunk translation + rotation.
    float uView[16];
    makeRotXYZ(0.34f, -0.97f, 0.0f, uView);
    float model[16];
    setIdentity(model);
    model[12] = 256.5f;
    model[13] = -18.25f;
    model[14] = -412.75f;
    float uMV[16], uMVP[16];
    mulMat4(uView, model, uMV);
    mulMat4(pMetal, uMV, uMVP);

    float buf[kPlanBVertMinFloats];
    writeBuf(buf, uView, uMVP, uMV);

    PlanBCameraMatrices out{};
    assert(planBExtractLiveCamera(buf, kPlanBVertMinFloats, out));

    // Check viewMat is pure rotation (translation zeroed) matching uView 3x3.
    assert(out.viewMat[12] == 0.0f && out.viewMat[13] == 0.0f && out.viewMat[14] == 0.0f && out.viewMat[15] == 1.0f);
    for (int c = 0; c < 3; ++c) {
        for (int r = 0; r < 3; ++r) {
            assert(std::fabs(out.viewMat[c * 4 + r] - uView[c * 4 + r]) < 1e-5f);
        }
    }
    assert(maxIdentityErr(out.viewMat, out.viewInv) < 1e-5f);
    assert(maxIdentityErr(out.projMat, out.projInv) < 1e-4f);

    // 3. Check OpenGL [-1, 1] NDC Z conversion, Y-up, RH -Z, FOV=70, near=0.025, far=512.
    assert(out.projMat[0] > 0.0f && out.projMat[5] > 0.0f);
    assert(std::fabs(out.projMat[11] - (-1.0f)) < 1e-5f);
    assert(std::fabs(out.fovDeg - 70.0f) < 0.05f);
    assert(std::fabs(out.nearPlane - 0.025f) < 1e-4f);
    assert(std::fabs(out.farPlane - 512.0f) < 0.5f);
    auto zNdcGL = [&](float zView) -> float {
        const float zClip = out.projMat[10] * zView + out.projMat[14];
        const float wClip = out.projMat[11] * zView + out.projMat[15];
        return zClip / wClip;
    };
    assert(std::fabs(zNdcGL(-0.025f) - (-1.0f)) < 1e-3f);
    assert(std::fabs(zNdcGL(-512.0f) - 1.0f) < 1e-3f);

    // 4. Reverse-Z Metal [0, 1] -> OpenGL [-1, 1] conversion.
    float pRev[16], pRevGL[16];
    makeMetalRevZInfPersp(75.0f, 1.5f, 0.05f, pRev);
    planBConvertMetalProjToGL(pRev, pRevGL);
    const float zNearRev = (pRevGL[10] * -0.05f + pRevGL[14]) / (pRevGL[11] * -0.05f);
    const float zFarRev = (pRevGL[10] * -10000.0f + pRevGL[14]) / (pRevGL[11] * -10000.0f);
    assert(std::fabs(zNearRev - (-1.0f)) < 1e-4f);
    assert(std::fabs(zFarRev - 1.0f) < 1e-3f);

    // 5. Infinite-far Standard Bedrock projection yields near=0.025, fallback far=512.0.
    float pInf[16];
    std::memset(pInf, 0, sizeof(pInf));
    pInf[0] = 0.39324f;
    pInf[5] = 0.56578f;
    pInf[10] = -1.0f;
    pInf[11] = -1.0f;
    pInf[14] = -0.025f;
    const float liveView[16] = {
         0.56078f, -0.27357f,  0.78146f, 0.0f,
         0.00000f,  0.94384f,  0.33041f, 0.0f,
        -0.82796f, -0.18529f,  0.52929f, 0.0f,
         0.00000f,  0.00000f,  0.00000f, 1.0f
    };
    float liveMV[16], liveMVP[16];
    std::memcpy(liveMV, liveView, sizeof(liveMV));
    liveMV[12] = -5.23f; liveMV[13] = -1.94f; liveMV[14] = 1.12f;
    mulMat4(pInf, liveMV, liveMVP);
    writeBuf(buf, liveView, liveMVP, liveMV);
    assert(planBExtractLiveCamera(buf, kPlanBVertMinFloats, out));
    assert(std::fabs(out.nearPlane - 0.025f) < 1e-4f);
    assert(std::fabs(out.farPlane - 512.0f) < 1e-3f);
    assert(std::fabs(out.projMat[5] / out.projMat[0] - (2360.0f / 1640.0f)) < 1e-2f);
    assert(out.viewMat[12] == 0.0f && out.viewMat[13] == 0.0f && out.viewMat[14] == 0.0f);

    // 6. Identity view matrix (looking straight along -Z) must be accepted.
    float id[16];
    setIdentity(id);
    mulMat4(pMetal, id, uMVP);
    writeBuf(buf, id, uMVP, id);
    assert(planBExtractLiveCamera(buf, kPlanBVertMinFloats, out));

    // 7. Rejections: null, truncated, NaN/Inf, singular MV, bad u_view det/scale, bad proj.
    assert(!planBExtractLiveCamera(nullptr, kPlanBVertMinFloats, out));
    assert(!planBExtractLiveCamera(buf, kPlanBVertMinFloats - 1, out));

    writeBuf(buf, uView, uMVP, uMV);
    buf[(kPlanBVertOffMVP / sizeof(float)) + 5] = std::numeric_limits<float>::quiet_NaN();
    assert(!planBExtractLiveCamera(buf, kPlanBVertMinFloats, out));

    writeBuf(buf, uView, uMVP, uMV);
    buf[(kPlanBVertOffView / sizeof(float)) + 0] = std::numeric_limits<float>::infinity();
    assert(!planBExtractLiveCamera(buf, kPlanBVertMinFloats, out));

    float singMV[16];
    std::memcpy(singMV, uMV, sizeof(singMV));
    singMV[0] = singMV[1] = singMV[2] = singMV[3] = 0.0f;
    writeBuf(buf, uView, uMVP, singMV);
    assert(!planBExtractLiveCamera(buf, kPlanBVertMinFloats, out));

    float scaledView[16];
    setIdentity(scaledView);
    scaledView[0] = 2.0f; scaledView[5] = 0.5f; scaledView[10] = 1.0f; // det=1 but not orthonormal
    mulMat4(pMetal, scaledView, uMVP);
    writeBuf(buf, scaledView, uMVP, scaledView);
    assert(!planBExtractLiveCamera(buf, kPlanBVertMinFloats, out));

    float badDetView[16];
    setIdentity(badDetView);
    badDetView[0] = 2.0f; badDetView[5] = 2.0f; badDetView[10] = 2.0f; // det=8
    mulMat4(pMetal, badDetView, uMVP);
    writeBuf(buf, badDetView, uMVP, badDetView);
    assert(!planBExtractLiveCamera(buf, kPlanBVertMinFloats, out));

    float badProj[16];
    makeMetalStdZPersp(70.0f, 1.5f, 0.025f, 512.0f, badProj);
    badProj[0] = 0.05f;
    mulMat4(badProj, uMV, uMVP);
    writeBuf(buf, uView, uMVP, uMV);
    assert(!planBExtractLiveCamera(buf, kPlanBVertMinFloats, out));

    float noPersp[16];
    makeMetalStdZPersp(70.0f, 1.5f, 0.025f, 512.0f, noPersp);
    noPersp[11] = 0.0f;
    mulMat4(noPersp, uMV, uMVP);
    writeBuf(buf, uView, uMVP, uMV);
    assert(!planBExtractLiveCamera(buf, kPlanBVertMinFloats, out));

    // 8. P01 is counter zero. Blended draws stay translucent.
    assert(planBClassifyPassKind(true, 0u) == 2u);
    assert(planBClassifyPassKind(true, 2u) == 1u);
    assert(planBClassifyPassKind(true, 3u) == 2u);
    assert(planBClassifyPassKind(true, 9u) == 2u);
    assert(planBClassifyPassKind(false, 1u) == 0u);
    assert(planBClassifyPassKind(false, 2u) == 1u);
    assert(planBClassifyPassKind(false, 3u) == 0u);
    assert(planBClassifyPassKind(false, 0u) == 0u);
    assert(planBClassifyPassKind(false, 9u) == 2u);

    // 9. Phase 2B: lightmap UV decoding (live ushort2Normalized 0..15 / 0..240 / 65535, int 0..15 / 0..240, norm [0,1]).
    float bl = 0.0f, sl = 0.0f;
    planBDecodeLightmapUV(0.0f, 15.0f / 65535.0f, bl, sl);
    assert(std::fabs(bl - 0.0f) < 1e-5f && std::fabs(sl - 1.0f) < 1e-4f);
    planBDecodeLightmapUV(0.0f, 13.0f / 65535.0f, bl, sl);
    assert(std::fabs(bl - 0.0f) < 1e-5f && std::fabs(sl - (13.0f / 15.0f)) < 1e-4f);
    planBDecodeLightmapUV(0.0f, 12.0f / 65535.0f, bl, sl);
    assert(std::fabs(bl - 0.0f) < 1e-5f && std::fabs(sl - (12.0f / 15.0f)) < 1e-4f);
    planBDecodeLightmapUV(15.0f / 65535.0f, 15.0f / 65535.0f, bl, sl);
    assert(std::fabs(bl - 1.0f) < 1e-4f && std::fabs(sl - 1.0f) < 1e-4f);
    planBDecodeLightmapUV(0.0f, 240.0f / 65535.0f, bl, sl);
    assert(std::fabs(bl - 0.0f) < 1e-5f && std::fabs(sl - 1.0f) < 1e-4f);
    planBDecodeLightmapUV(128.0f / 65535.0f, 240.0f / 65535.0f, bl, sl);
    assert(std::fabs(bl - (128.0f / 240.0f)) < 1e-4f && std::fabs(sl - 1.0f) < 1e-4f);
    planBDecodeLightmapUV(0.0f, 0.0f, bl, sl);
    assert(bl == 0.0f && sl == 0.0f);
    planBDecodeLightmapUV(7.0f, 15.0f, bl, sl);
    assert(std::fabs(bl - (7.0f / 15.0f)) < 1e-5f && std::fabs(sl - 1.0f) < 1e-5f);
    planBDecodeLightmapUV(0.25f, 0.8f, bl, sl);
    assert(std::fabs(bl - 0.25f) < 1e-5f && std::fabs(sl - 0.8f) < 1e-5f);
    planBDecodeLightmapUV(std::numeric_limits<float>::quiet_NaN(), -0.5f, bl, sl);
    assert(bl == 0.0f && sl == 0.0f);
    planBDecodeLightmapUV(20.0f, std::numeric_limits<float>::infinity(), bl, sl);
    assert(std::fabs(bl - (20.0f / 240.0f)) < 1e-5f && sl == 0.0f);
    planBDecodeLightmapUV(300.0f, 240.0f, bl, sl);
    assert(bl == 1.0f && std::fabs(sl - 1.0f) < 1e-5f);

    // 10. Phase 2B: outward eye-facing view-space normal orientation & degenerate fallback.
    const float vp[3] = {1.0f, -2.0f, -5.0f}; // -viewPos = (-1, 2, 5)
    float outN[3] = {};
    const float inwardN[3] = {0.0f, 0.0f, -2.0f};
    planBOrientViewNormal(inwardN, vp, outN);
    assert(std::fabs(outN[0]) < 1e-6f && std::fabs(outN[1]) < 1e-6f && std::fabs(outN[2] - 1.0f) < 1e-6f);
    const float outwardN[3] = {0.0f, 3.0f, 4.0f};
    planBOrientViewNormal(outwardN, vp, outN);
    assert(std::fabs(outN[1] - 0.6f) < 1e-5f && std::fabs(outN[2] - 0.8f) < 1e-5f);
    const float zeroN[3] = {0.0f, 0.0f, 0.0f};
    planBOrientViewNormal(zeroN, vp, outN);
    assert(outN[0] == 0.0f && outN[1] == 0.0f && outN[2] == 1.0f);

    // 11. Phase 2B: SEUS spheremap encode/decode round-trip (front hemisphere z >= 0).
    const float testNormals[][3] = {
        { 0.0f,  0.0f, 1.0f},
        { 1.0f,  0.0f, 0.0f},
        {-1.0f,  0.0f, 0.0f},
        { 0.0f,  1.0f, 0.0f},
        { 0.0f, -1.0f, 0.0f},
        {-0.6f,  0.5f, std::sqrt(1.0f - 0.36f - 0.25f)},
        { 0.3f, -0.7f, std::sqrt(1.0f - 0.09f - 0.49f)},
        { 0.4f,  0.4f, std::sqrt(1.0f - 0.16f - 0.16f)},
    };
    for (const auto &tn : testNormals) {
        float sx = 0.0f, sy = 0.0f, dx = 0.0f, dy = 0.0f, dz = 0.0f;
        planBEncodeSEUSSpheremap(tn[0], tn[1], tn[2], sx, sy);
        assert(sx >= 0.0f && sx <= 1.0f && sy >= 0.0f && sy <= 1.0f);
        planBDecodeSEUSSpheremap(sx, sy, dx, dy, dz);
        assert(std::fabs(dx - tn[0]) < 1e-4f);
        assert(std::fabs(dy - tn[1]) < 1e-4f);
        assert(std::fabs(dz - tn[2]) < 1e-4f);
    }
    float sx0 = 0.0f, sy0 = 0.0f;
    planBEncodeSEUSSpheremap(0.0f, 0.0f, 0.0f, sx0, sy0);
    assert(std::fabs(sx0 - 0.5f) < 1e-5f && std::fabs(sy0 - 0.5f) < 1e-5f);

    // 12. Phase 2B: octahedral encoding bounds and pole sanity.
    float ox = 0.0f, oy = 0.0f;
    planBEncodeOctahedral(0.0f, 0.0f, 1.0f, ox, oy);
    assert(std::fabs(ox - 0.5f) < 1e-5f && std::fabs(oy - 0.5f) < 1e-5f);
    planBEncodeOctahedral(0.0f, 0.0f, -1.0f, ox, oy);
    assert(ox >= 0.0f && ox <= 1.0f && oy >= 0.0f && oy <= 1.0f);
    assert(std::fabs(ox - 1.0f) < 1e-5f && std::fabs(oy - 1.0f) < 1e-5f);
    planBEncodeOctahedral(0.0f, 0.0f, 0.0f, ox, oy);
    assert(std::fabs(ox - 0.5f) < 1e-5f && std::fabs(oy - 0.5f) < 1e-5f);
    planBEncodeOctahedral(-0.6f, 0.5f, -0.6245f, ox, oy);
    assert(ox >= 0.0f && ox <= 1.0f && oy >= 0.0f && oy <= 1.0f);

    std::printf("PLANB_MATH_TESTS_PASS\n");
    return 0;
}
