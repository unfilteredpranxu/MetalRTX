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

// P01 is index zero. Classify only after matching the RenderChunk signature.
static inline uint8_t planBClassifyPassKind(bool blendingEnabled, uint32_t worldPassIndex) {
    if (worldPassIndex == 1u) return 0; // P02 opaque, even with an inherited blend descriptor.
    if (worldPassIndex == 2u) return 1; // P03
    if (blendingEnabled || worldPassIndex == 9u) return 2; // P10
    return 0;
}

// Decode Bedrock Standard RenderChunk a_texcoord1 (blockLight, skyLight) to [0, 1].
// Supports ushort2Normalized (0..15 or 0..240 / 65535.0), integer (0..15 or 0..240), and normalized [0, 1].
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
