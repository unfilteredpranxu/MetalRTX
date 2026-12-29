// MetalRTXPlanBMath.h — pure C++17 Plan B camera matrix extraction & conversion
// (no Obj-C/Metal imports; unit-testable on Linux).
#ifndef METALRTX_PLANB_MATH_H
#define METALRTX_PLANB_MATH_H

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <cstring>

// Verified live iPad A16 Standard Bedrock 26.70 RenderChunk vertex buffer(0) offsets
// (pass=3 draw=0, offset=406944, all matrices column-major float[16]):
static constexpr size_t kPlanBVertOffView = 0x030;   // floats[12..27]
static constexpr size_t kPlanBVertOffMVP = 0x0B0;    // floats[44..59]
static constexpr size_t kPlanBVertOffMV = 0x0F0;     // floats[60..75]
static constexpr size_t kPlanBVertMinBytes = 0x130;  // 304 bytes = 76 floats
static constexpr size_t kPlanBVertMinFloats = kPlanBVertMinBytes / sizeof(float);

struct PlanBCameraMatrices {
    float viewMat[16] = {};
    float viewInv[16] = {};
    float projMat[16] = {};
    float projInv[16] = {};
    float nearPlane = 0.025f;
    float farPlane = 512.0f;
    float fovDeg = 70.0f;
    bool reversedZ = false;
};

// Java celestial time eases the two halves of the day around solar noon.
static inline float planBSunAngle(float ticks) {
    float phase = ticks / 24000.0f - 0.25f;
    phase -= std::floor(phase);
    const float eased = 0.5f - 0.5f * std::cos(phase * 3.14159265359f);
    const float angle = (2.0f * phase + eased) / 3.0f + 0.25f;
    return angle - std::floor(angle);
}

static inline void planBSunWorld(float angle, float rotationDegrees, float out[3]) {
    const float theta = angle * 6.28318530718f;
    const float tilt = rotationDegrees * 0.01745329252f;
    const float elevation = std::sin(theta);
    out[0] = std::cos(theta);
    out[1] = elevation * std::cos(tilt);
    out[2] = -elevation * std::sin(tilt);
}

// Metal's fullscreen UV and fragment coordinates increase down the screen.
// P' = diag(1,-1,1,1) P, inverse(P') = inverse(P) diag(1,-1,1,1).
static inline void planBPostProjection(float p[16], float inv[16], float previous[16]) {
    for (int i = 0; i < 4; ++i) {
        p[4*i + 1] = -p[4*i + 1];
        previous[4*i + 1] = -previous[4*i + 1];
        inv[4 + i] = -inv[4 + i];
    }
}

static inline bool planBIsFinite16(const float m[16]) {
    if (!m) return false;
    for (int i = 0; i < 16; ++i) {
        if (!std::isfinite(m[i])) return false;
    }
    return true;
}

// Column-major 4x4 multiply: out = a * b (element (row, col) at [col * 4 + row]).
static inline void planBMat4MulDouble(const double a[16], const double b[16], double out[16]) {
    double tmp[16];
    for (int c = 0; c < 4; ++c) {
        for (int r = 0; r < 4; ++r) {
            double acc = 0.0;
            for (int k = 0; k < 4; ++k) {
                acc += a[k * 4 + r] * b[c * 4 + k];
            }
            tmp[c * 4 + r] = acc;
        }
    }
    std::memcpy(out, tmp, sizeof(tmp));
}

// Exact column-major 4x4 matrix inverse (cofactor/adjugate) in double precision.
static inline bool planBInvertMat4Double(const double m[16], double out[16], double minAbsDet = 1e-6) {
    double inv[16];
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

    const double det = m[0] * inv[0] + m[1] * inv[4] + m[2] * inv[8] + m[3] * inv[12];
    if (!std::isfinite(det) || std::fabs(det) < minAbsDet) return false;
    const double invDet = 1.0 / det;
    for (int i = 0; i < 16; ++i) {
        const double v = inv[i] * invDet;
        if (!std::isfinite(v)) return false;
        out[i] = v;
    }
    return true;
}

static inline bool planBInvertMat4(const float m[16], float out[16], float minAbsDet = 1e-6f) {
    if (!m || !out || !planBIsFinite16(m)) return false;
    double md[16];
    double invd[16];
    for (int i = 0; i < 16; ++i) md[i] = static_cast<double>(m[i]);
    if (!planBInvertMat4Double(md, invd, static_cast<double>(minAbsDet))) return false;
    for (int i = 0; i < 16; ++i) {
        const float v = static_cast<float>(invd[i]);
        if (!std::isfinite(v)) return false;
        out[i] = v;
    }
    return true;
}

// Convert column-major Metal [0, 1] NDC Z projection to OpenGL [-1, 1] NDC Z
// matching tryExtractVVPerspectiveProj & OptiFine/Iris gbufferProjection convention:
//   - Column-major float[16], Y-up (p[5] > 0), right-handed -Z forward (p[11] = -1).
//   - Standard-Z Metal [0, 1]: row2_gl = 2.0 * row2_metal - row3_metal.
//   - Reverse-Z Metal [0, 1]:  row2_gl = row3_metal - 2.0 * row2_metal.
static inline void planBConvertMetalProjToGL(const float pMetal[16], float outGL[16]) {
    std::memcpy(outGL, pMetal, sizeof(float) * 16);
    if (std::fabs(pMetal[10]) < 0.05f && pMetal[14] > 0.0f) {
        outGL[2]  = pMetal[3]  - 2.0f * pMetal[2];
        outGL[6]  = pMetal[7]  - 2.0f * pMetal[6];
        outGL[10] = pMetal[11] - 2.0f * pMetal[10];
        outGL[14] = pMetal[15] - 2.0f * pMetal[14];
    } else {
        outGL[2]  = 2.0f * pMetal[2]  - pMetal[3];
        outGL[6]  = 2.0f * pMetal[6]  - pMetal[7];
        outGL[10] = 2.0f * pMetal[10] - pMetal[11];
        outGL[14] = 2.0f * pMetal[14] - pMetal[15];
    }
}

// Extract positive near/far clip planes from an OpenGL [-1, 1] perspective matrix.
// For RH (g11 = -1): g10 = -(f+n)/(f-n), g14 = -2fn/(f-n)
//   => near = g14 / (g10 + g11), far = g14 / (g10 - g11).
// Clamps/falls back cleanly for infinite-far projections (like Standard Bedrock).
static inline void planBExtractNearFarFromGLProj(const float projGL[16],
                                                 float &outNear,
                                                 float &outFar,
                                                 float fallbackNear = 0.025f,
                                                 float fallbackFar = 512.0f) {
    outNear = fallbackNear;
    outFar = fallbackFar;
    const float g10 = projGL[10];
    const float g11 = projGL[11];
    const float g14 = projGL[14];
    const float sign = (g11 < 0.0f) ? 1.0f : -1.0f;

    const float nearDenom = g10 + g11;
    if (std::fabs(nearDenom) > 1e-4f) {
        const float nRec = (sign * g14) / nearDenom;
        if (std::isfinite(nRec) && nRec >= 0.005f && nRec <= 10.0f) {
            outNear = nRec;
        }
    }

    const float farDenom = g10 - g11;
    if (std::fabs(farDenom) > 1e-6f) {
        const float fRec = (sign * g14) / farDenom;
        if (std::isfinite(fRec) && fRec >= outNear + 1.0f) {
            outFar = fRec;
        }
    }
}

// Extract validated OptiFine/Iris-compatible camera matrices from Standard Bedrock
// RenderChunk vertex buffer(0) (minimum 0x130 bytes / 76 floats).
static inline bool planBExtractLiveCamera(const float *vertBuf0Floats,
                                          size_t floatCount,
                                          PlanBCameraMatrices &out) {
    if (!vertBuf0Floats || floatCount < kPlanBVertMinFloats) return false;

    const float *uView = vertBuf0Floats + (kPlanBVertOffView / sizeof(float));
    const float *uMVP  = vertBuf0Floats + (kPlanBVertOffMVP  / sizeof(float));
    const float *uMV   = vertBuf0Floats + (kPlanBVertOffMV   / sizeof(float));

    if (!planBIsFinite16(uView) || !planBIsFinite16(uMVP) || !planBIsFinite16(uMV)) {
        return false;
    }

    // Validate u_view upper-left 3x3 is an orthonormal camera rotation (|det| in [0.90, 1.10]).
    if (std::fabs(uView[3]) > 0.05f || std::fabs(uView[7]) > 0.05f || std::fabs(uView[11]) > 0.05f ||
        std::fabs(uView[15] - 1.0f) > 0.05f) {
        return false;
    }
    const double c0[3] = {uView[0], uView[1], uView[2]};
    const double c1[3] = {uView[4], uView[5], uView[6]};
    const double c2[3] = {uView[8], uView[9], uView[10]};
    auto lenSq3 = [](const double v[3]) { return v[0] * v[0] + v[1] * v[1] + v[2] * v[2]; };
    auto dot3   = [](const double a[3], const double b[3]) { return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]; };
    const double l0 = lenSq3(c0), l1 = lenSq3(c1), l2 = lenSq3(c2);
    if (l0 < 0.85 || l0 > 1.15 || l1 < 0.85 || l1 > 1.15 || l2 < 0.85 || l2 > 1.15) return false;
    if (std::fabs(dot3(c0, c1)) > 0.08 || std::fabs(dot3(c0, c2)) > 0.08 || std::fabs(dot3(c1, c2)) > 0.08) {
        return false;
    }
    const double det3 = c0[0] * (c1[1] * c2[2] - c1[2] * c2[1]) -
                        c1[0] * (c0[1] * c2[2] - c0[2] * c2[1]) +
                        c2[0] * (c0[1] * c1[2] - c0[2] * c1[1]);
    if (!std::isfinite(det3) || std::fabs(det3) < 0.90 || std::fabs(det3) > 1.10) return false;

    // Pure camera rotation with zero translation (OptiFine/Iris gbufferModelView convention).
    float viewMat[16] = {
        uView[0], uView[1], uView[2],  0.0f,
        uView[4], uView[5], uView[6],  0.0f,
        uView[8], uView[9], uView[10], 0.0f,
        0.0f,     0.0f,     0.0f,      1.0f
    };
    float viewInv[16] = {};
    if (!planBInvertMat4(viewMat, viewInv, 1e-6f)) return false;

    // Recover P_metal = u_modelViewProj * inverse(u_modelView) in double precision
    // to prevent catastrophic cancellation when chunk translations are large.
    double mvpD[16], mvD[16], mvInvD[16], pMetalD[16];
    for (int i = 0; i < 16; ++i) {
        mvpD[i] = static_cast<double>(uMVP[i]);
        mvD[i]  = static_cast<double>(uMV[i]);
    }
    if (!planBInvertMat4Double(mvD, mvInvD, 1e-6)) return false;
    planBMat4MulDouble(mvpD, mvInvD, pMetalD);

    float pMetal[16];
    for (int i = 0; i < 16; ++i) {
        const float v = static_cast<float>(pMetalD[i]);
        if (!std::isfinite(v)) return false;
        pMetal[i] = v;
    }

    // Validate recovered Metal perspective structure (Y-up, finite off-diagonals).
    if (pMetal[0] <= 0.1f || pMetal[0] >= 8.0f || pMetal[5] <= 0.1f || pMetal[5] >= 8.0f) return false;
    if (std::fabs(pMetal[11]) <= 0.01f) return false;
    if (std::fabs(pMetal[1]) > 0.05f || std::fabs(pMetal[2]) > 0.05f || std::fabs(pMetal[3]) > 0.05f ||
        std::fabs(pMetal[4]) > 0.05f || std::fabs(pMetal[6]) > 0.05f || std::fabs(pMetal[7]) > 0.05f ||
        std::fabs(pMetal[12]) > 0.05f || std::fabs(pMetal[13]) > 0.05f ||
        std::fabs(pMetal[8]) > 0.10f || std::fabs(pMetal[9]) > 0.10f ||
        std::fabs(pMetal[15]) > 0.05f) {
        return false;
    }

    float projGL[16];
    planBConvertMetalProjToGL(pMetal, projGL);
    if (!planBIsFinite16(projGL)) return false;
    if (std::fabs(projGL[0]) <= 0.1f || std::fabs(projGL[5]) <= 0.1f || std::fabs(projGL[11]) <= 0.01f) {
        return false;
    }

    float projInv[16];
    if (!planBInvertMat4(projGL, projInv, 1e-6f)) return false;

    // Sanity check invProj * proj ~= I (max element error < 1e-2).
    double prodD[16], pGLD[16], pInvD[16];
    for (int i = 0; i < 16; ++i) {
        pGLD[i] = static_cast<double>(projGL[i]);
        pInvD[i] = static_cast<double>(projInv[i]);
    }
    planBMat4MulDouble(pInvD, pGLD, prodD);
    double maxErr = 0.0;
    for (int c = 0; c < 4; ++c) {
        for (int r = 0; r < 4; ++r) {
            const double target = (r == c) ? 1.0 : 0.0;
            maxErr = std::max(maxErr, std::fabs(prodD[c * 4 + r] - target));
        }
    }
    if (!std::isfinite(maxErr) || maxErr > 1e-2) return false;

    float nearZ = 0.025f;
    float farZ = 512.0f;
    planBExtractNearFarFromGLProj(projGL, nearZ, farZ, 0.025f, 512.0f);
    const float fovDeg = 2.0f * std::atan(1.0f / projGL[5]) * (180.0f / 3.14159265358979323846f);
    if (!std::isfinite(fovDeg) || fovDeg < 10.0f || fovDeg > 170.0f) return false;

    std::memcpy(out.viewMat, viewMat, sizeof(out.viewMat));
    std::memcpy(out.viewInv, viewInv, sizeof(out.viewInv));
    std::memcpy(out.projMat, projGL, sizeof(out.projMat));
    std::memcpy(out.projInv, projInv, sizeof(out.projInv));
    out.nearPlane = nearZ;
    out.farPlane = farZ;
    out.reversedZ = std::fabs(pMetal[10]) < 0.05f && pMetal[14] > 0.0f;
    out.fovDeg = fovDeg;
    return true;
}

// Standard camera-relative chunks translate by sectionOrigin - camera.
// The 16-block grid identifies position modulo 16, independent of draw
// order. Unwrap to the nearest section of the last continuous position.
static inline bool planBSectionCamera(const float *mv, const float *viewInverse,
                                      const float *previous, float out[3]) {
    if (!planBIsFinite16(mv) || !planBIsFinite16(viewInverse) ||
        std::fabs(mv[15] - 1.f) > 0.001f) return false;
    for (int i = 0; i < 3; ++i) {
        const double camera = -(double(viewInverse[i]) * mv[12] +
                                double(viewInverse[4+i]) * mv[13] +
                                double(viewInverse[8+i]) * mv[14]);
        if (!std::isfinite(camera) || std::fabs(camera) > 3.1e7) return false;
        const double anchor = previous ? previous[i] : (i == 1 ? 64.0 : 0.0);
        out[i] = float(camera + 16.0 * std::round((anchor - camera) / 16.0));
    }
    return true;
}

// Invert the same eased solar arc used by planBSunAngle.
static inline float planBTicksFromSun(float x, float y) {
    double turn = std::atan2(double(-x), double(y)) / 6.283185307179586;
    if (turn < 0.0) turn += 1.0;
    double lo = 0.0, hi = 1.0;
    for (int i = 0; i < 24; ++i) {
        const double mid = (lo + hi) * 0.5;
        if ((2.0*mid + 0.5 - 0.5*std::cos(mid * 3.141592653589793)) / 3.0 < turn)
            lo = mid;
        else
            hi = mid;
    }
    return float(std::fmod(6000.0 + 12000.0 * (lo + hi), 24000.0));
}

// A disc is a scaled affine transform. Translation points along its local
// +Y column. Use the world model at byte 0x90, or undo the camera rotation
// on the model-view at 0x40 when only the MVP and MV prefix was captured.
static inline bool planBDiscTime(const float *vb, size_t floats, const float *view,
                                 bool moon, float &ticks) {
    if (!vb || floats < 32 || !planBIsFinite16(vb) || !planBIsFinite16(vb+16)) return false;
    const float *mv = vb + 16;
    if (std::fabs(vb[15] + mv[14]) > .01f || std::fabs(mv[15]-1.f) > .001f) return false;
    float world[3] = {};
    if (floats >= 52) {
        const float *model = vb + 36;
        if (!planBIsFinite16(model) || std::fabs(model[15]-1.f) > .001f) return false;
        std::memcpy(world,model+12,sizeof(world));
    } else if (planBIsFinite16(view)) {
        for (int i=0;i<3;++i)
            for (int k=0;k<3;++k) world[i] += view[4*i+k] * mv[12+k];
    } else return false;
    const float r = std::hypot(world[0],world[1]);
    const float scale = std::sqrt(mv[4]*mv[4]+mv[5]*mv[5]+mv[6]*mv[6]);
    if (!std::isfinite(r) || r < .001f || std::fabs(world[2]) > .001f*r ||
        !std::isfinite(scale) || scale < .001f) return false;
    for (int i=0;i<3;++i) {
        if (std::fabs(mv[12+i] - r * mv[4+i]/scale) > .001f*r) return false;
        if (view) {
            const float projected = view[i]*world[0] + view[i+4]*world[1] + view[i+8]*world[2];
            if (!std::isfinite(projected) || std::fabs(projected-mv[12+i]) > .001f*r) return false;
        }
    }
    const float sign = moon ? -1.f : 1.f;
    ticks = planBTicksFromSun(sign*world[0], sign*world[1]);
    return true;
}

// Only classify the bright and dark endpoints observed in the Standard
// sky probes. A gray horizon is not a clock. Sky input is asynchronous and
// cannot reverse a newly captured disc when a command jumps across noon.
struct PlanBSolarSample {
    float ticks;
    const char *source;
};

inline PlanBSolarSample planBSelectTime(float disc, const char *name, float stars,
                                       float sky, float lightmap, float previous) {
    const bool day = sky >= .512f && lightmap >= .843f;
    const bool night = sky > 0.f && sky <= .046f && lightmap >= 0.f && lightmap < .843f;
    auto matches = [&](float t) {
        const float angle = planBSunAngle(t);
        return (day && angle < .5f) || (night && angle >= .5f);
    };
    if (disc >= 0.f && name) {
        if (stars >= 0.f && !matches(disc) && matches(stars)) return {stars,"stars"};
        return {disc,name};
    }
    if (stars >= 0.f) return {stars,"stars"};
    if (previous >= 0.f && (matches(previous) || (!day && !night))) return {previous,"held"};
    // Luminance alone identifies a half-cycle, never an exact tick.
    if (night) return {18000.f,"dark-sky"};
    if (day) return {6000.f,"bright-sky"};
    return {6000.f,"unobserved"};
}

// Space is unchanged except for the camera basis. Compute the three
// pack vectors from one unit orbit so the shadow camera uses the same body.
inline void planBCelestialView(const float world[3], const float view[16],
                               float sun[3], float moon[3], float shadow[3]) {
    for (int i=0; i<3; ++i) {
        sun[i] = (view[i]*world[0]+view[i+4]*world[1]+view[i+8]*world[2])*100.f;
        moon[i] = -sun[i];
        shadow[i] = world[1] >= 0.f ? sun[i] : moon[i];
    }
}

static inline float planBApproachWeather(float current, float target, float rate, float dt) {
    const float value = target + (current - target) * std::exp(-rate * dt);
    return std::fabs(value-target) < 0.0001f ? target : value;
}

// The additive star sphere rotates in the XY plane about +Z.
// Its first column carries the eased angle from solar noon, scaled by
// the sphere radius. Reject translated discs and non-rigid transforms.
static inline bool planBStarTime(const float *model, float &ticks) {
    if (!planBIsFinite16(model)) return false;
    const float r = model[10];
    if (r < 0.1f || r > 4.f || std::fabs(model[15] - 1.f) > 0.001f ||
        std::fabs(model[0]-model[5]) + std::fabs(model[1]+model[4]) > 0.001f ||
        std::fabs(std::hypot(model[0], model[1]) - r) > 0.001f) return false;
    for (int i : {2,3,6,7,8,9,11,12,13,14})
        if (std::fabs(model[i]) > 0.001f) return false;
    ticks = planBTicksFromSun(-model[1], model[0]);
    return true;
}

constexpr size_t kActorMVP = 0x50;
constexpr size_t kActorPose = 0x90;
constexpr size_t kActorVertexGlobals = 1504;

// Only expose a consecutive, finite affine palette, never the rest of
// the ring buffer. The actor global block begins with a Metal MVP.
static inline unsigned planBActorPoseCount(const float *block, size_t bytes) {
    if (!block || bytes < kActorPose + 64 ||
        !planBIsFinite16(block + kActorMVP / sizeof(float))) return 0;
    unsigned n = 0;
    while (kActorPose + (n+1)*64 <= std::min(bytes, kActorVertexGlobals)) {
        const float *m = block + kActorPose / sizeof(float) + 16*n;
        if (!planBIsFinite16(m) || std::fabs(m[15]-1.f) > 1e-4f ||
            std::fabs(m[3]) + std::fabs(m[7]) + std::fabs(m[11]) > 1e-4f) break;
        ++n;
    }
    return n;
}

static inline bool planBActorMatrices(const float *metalMVP, const float *glInverse,
                                      bool reversed, float *forwardMVP, float *modelView) {
    if (!planBIsFinite16(metalMVP) || !planBIsFinite16(glInverse)) return false;
    for (int col = 0; col < 16; col += 4) {
        for (int i = 0; i < 4; ++i) forwardMVP[col+i] = metalMVP[col+i];
        if (reversed) forwardMVP[col+2] = metalMVP[col+3] - metalMVP[col+2];
        for (int row = 0; row < 4; ++row) {
            double sum = 0;
            for (int i = 0; i < 4; ++i) {
                const double value = i == 2 ? 2.0*forwardMVP[col+2] - forwardMVP[col+3] : forwardMVP[col+i];
                sum += glInverse[i*4+row] * value;
            }
            modelView[col+row] = float(sum);
        }
    }
    // Avoid amplifying depth quantization in w at long distances.
    modelView[3] = modelView[7] = modelView[11] = 0;
    modelView[15] = 1;
    return planBIsFinite16(modelView);
}

// Invert an orthonormal section view at the eye or an actor origin.
// Both native translations are in the same camera-relative view space.
inline float planBSectionPoint(const float *mv, const float *viewPosition, float local[3]) {
    float lowerBound = 0.f;
    for (int i=0;i<3;++i) {
        local[i] = 0.f;
        for (int k=0;k<3;++k) local[i] += mv[4*i+k] * (viewPosition[k]-mv[12+k]);
        const float outside = local[i] - std::clamp(local[i],0.f,16.f);
        lowerBound += outside*outside;
    }
    return lowerBound;
}

// Convert raw RenderChunk lightmap UVs to normalized block and sky.
static inline void planBDecodeLightmapUV(float rawU, float rawV, float &outBL, float &outSL) {
    float u = std::isfinite(rawU) ? rawU : 0.0f;
    float v = std::isfinite(rawV) ? rawV : 0.0f;
    const float lmMax = std::max(u, v);
    if (lmMax > 0.0f && lmMax < 15.5f / 65535.f) {
        u *= (65535.0f / 15.0f);
        v *= (65535.0f / 15.0f);
    } else if (lmMax >= 15.5f / 65535.f && lmMax < 240.5f / 65535.f) {
        u *= (65535.0f / 240.0f);
        v *= (65535.0f / 240.0f);
    } else if (lmMax > 1.001f) {
        const float denom = (lmMax > 15.5f) ? 240.0f : 15.0f;
        u /= denom;
        v /= denom;
    }
    outBL = std::clamp(u, 0.0f, 1.0f);
    outSL = std::clamp(v, 0.0f, 1.0f);
}

// Guard and orient a view-space geometric normal toward the camera (-viewPos).
static inline void planBOrientViewNormal(const float rawN[3], const float viewPos[3], float outN[3]) {
    const float lenSq = rawN[0] * rawN[0] + rawN[1] * rawN[1] + rawN[2] * rawN[2];
    if (!std::isfinite(lenSq) || lenSq <= 1e-12f) {
        outN[0] = 0.0f;
        outN[1] = 0.0f;
        outN[2] = 1.0f;
        return;
    }
    const float inv = 1.0f / std::sqrt(lenSq);
    float nx = rawN[0] * inv;
    float ny = rawN[1] * inv;
    float nz = rawN[2] * inv;
    const float eyeDot = nx * (-viewPos[0]) + ny * (-viewPos[1]) + nz * (-viewPos[2]);
    if (eyeDot < 0.0f) {
        nx = -nx;
        ny = -ny;
        nz = -nz;
    }
    outN[0] = nx;
    outN[1] = ny;
    outN[2] = nz;
}

// Mirrors mrtxEncodeOctahedral in MetalRTXShaders.h.
static inline void planBEncodeOctahedral(float nx, float ny, float nz, float &ox, float &oy) {
    const float sum = std::fabs(nx) + std::fabs(ny) + std::fabs(nz);
    const float px = (sum > 1e-6f) ? (nx / sum) : 0.0f;
    const float py = (sum > 1e-6f) ? (ny / sum) : 0.0f;
    const float pz = (sum > 1e-6f) ? (nz / sum) : 1.0f;
    float ex = px;
    float ey = py;
    if (pz < 0.0f) {
        ex = (1.0f - std::fabs(py)) * ((px >= 0.0f) ? 1.0f : -1.0f);
        ey = (1.0f - std::fabs(px)) * ((py >= 0.0f) ? 1.0f : -1.0f);
    }
    ox = std::clamp(ex * 0.5f + 0.5f, 0.0f, 1.0f);
    oy = std::clamp(ey * 0.5f + 0.5f, 0.0f, 1.0f);
}

// Mirrors mrtxEncodeSEUSSpheremap in MetalRTXShaders.h (matches SEUS-Renewed Common.inc DecodeNormal).
static inline void planBEncodeSEUSSpheremap(float nx, float ny, float nz, float &sx, float &sy) {
    const float p = std::sqrt(std::max(nz * 8.0f + 8.0f, 1e-4f));
    sx = std::clamp(nx / p + 0.5f, 0.0f, 1.0f);
    sy = std::clamp(ny / p + 0.5f, 0.0f, 1.0f);
}

static inline void planBDecodeSEUSSpheremap(float sx, float sy, float &nx, float &ny, float &nz) {
    const float fx = sx * 4.0f - 2.0f;
    const float fy = sy * 4.0f - 2.0f;
    const float f = fx * fx + fy * fy;
    const float g = std::sqrt(std::max(1.0f - f * 0.25f, 0.0f));
    nx = fx * g;
    ny = fy * g;
    nz = 1.0f - f * 0.5f;
}

#endif /* METALRTX_PLANB_MATH_H */
