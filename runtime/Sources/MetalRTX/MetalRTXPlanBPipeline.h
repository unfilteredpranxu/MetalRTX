// Standard Bedrock Plan B. Shared by the pack loader, replay and host tests.
#pragma once

#include "MetalRTXPlanBClassifier.h"
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <string>
#include <string_view>

namespace planb {

enum class Stage { BeforeTerrain, Deferred, Composite, All };

// Metal PSOs encode the pixel format of every attachment, including unused
// sinks. Keep order and all 16 bits of each MTLPixelFormat in the cache key.
constexpr uint64_t mrtKey(uint16_t c0, uint16_t c1, uint16_t c2, uint16_t c3) {
    return uint64_t(c0) | (uint64_t(c1) << 16) | (uint64_t(c2) << 32) | (uint64_t(c3) << 48);
}

enum class ShadowInput { None, Depth, Color };

// Only the three verified Bedrock RenderChunk layers carry pack material IDs.
struct LayerIDs { int32_t solid, cutout, translucent; };
constexpr int32_t layerMaterial(Route route, LayerIDs ids) {
    return route == Route::Solid ? ids.solid : route == Route::Cutout ? ids.cutout :
           route == Route::Water ? ids.translucent : -1;
}
constexpr bool isShadowCaster(Route route) {
    return route == Route::Solid || route == Route::Cutout;
}

constexpr ShadowInput shadowInput(std::string_view name) {
    if (name == "shadow" || name == "watershadow" || name == "shadowtex0" || name == "shadowtex1" ||
        name == "shadowtex0hw" || name == "shadowtex1hw") return ShadowInput::Depth;
    if (name == "shadowcolor" || name == "shadowcolor0" || name == "shadowcolor1" ||
        name == "watershadowcolor") return ShadowInput::Color;
    return ShadowInput::None;
}

constexpr bool validShadowSize(unsigned width, unsigned height, unsigned requested) {
    return requested && width == requested && height == requested;
}

// A draw may only use a program with an actual pipeline, never an empty
// manifest entry. Missing optional programs may inherit a terrain program.
enum class DrawProgram { Terrain, Cutout, Water, Missing };
constexpr DrawProgram drawProgram(unsigned kind, bool terrain, bool cutout, bool water) {
    if (!terrain) return DrawProgram::Missing;
    if (kind == 1 && cutout) return DrawProgram::Cutout;
    if (kind == 2 && water) return DrawProgram::Water;
    return DrawProgram::Terrain;
}

inline bool unitSun(const float *position, float *direction) {
    const float length2 = position[0]*position[0] + position[1]*position[1] + position[2]*position[2];
    if (!std::isfinite(length2) || length2 < 1e-12f) return false;
    const float scale = 1.f / std::sqrt(length2);
    for (unsigned i = 0; i < 3; ++i) direction[i] = position[i] * scale;
    return true;
}

constexpr uint32_t slotBit(int slot) {
    return slot >= 0 && slot < 16 ? 1u << slot : 0u;
}

// A suffix such as "_composite3" identifies an earlier pass. Never coerce
// malformed names to colortex0 via NSString.integerValue.
inline int parseSlot(std::string_view name) {
    constexpr std::string_view legacy[] = {"gcolor", "gdepth", "gnormal", "composite",
                                           "gaux1", "gaux2", "gaux3", "gaux4"};
    if (name.substr(0, 8) != "colortex") {
        for (int i = 0; i < 8; ++i) if (name == legacy[i]) return i;
        return -1;
    }
    name.remove_prefix(8);
    name = name.substr(0, name.find('_'));
    if (name.empty() || name.size() > 2) return -1;
    int slot = 0;
    for (char c : name) {
        if (c < '0' || c > '9') return -1;
        slot = 10 * slot + c - '0';
    }
    return slot < 16 ? slot : -1;
}

// Full-size post passes reading the screen at 1:1 or explicit LOD zero
// can use the non-mip sampler. Any indirect or unrecognized use keeps mips.
inline bool baseLevelPostReads(std::string_view msl) {
    constexpr std::string_view prefix = "_mrtx_tex_colortex";
    bool sampled = false;
    size_t pos = 0;
    while ((pos = msl.find(prefix, pos)) != std::string_view::npos) {
        pos += prefix.size();
        while (pos < msl.size() && msl[pos] >= '0' && msl[pos] <= '9') ++pos;
        const auto tail = msl.substr(pos);
        if (tail.substr(0, 11) == " [[texture(") continue;
        if (tail.substr(0, 8) != ".sample(") return false;
        int depth = 1;
        size_t end = 8;
        while (end < tail.size() && depth) {
            if (tail[end] == '(') ++depth;
            if (tail[end] == ')') --depth;
            ++end;
        }
        if (depth) return false;
        auto call = tail.substr(0, end);
        constexpr std::string_view zero = ", level(0.0))";
        if (call != ".sample(_mrtx_lin_samp, in.uv)" &&
            (call.size() < zero.size() || call.substr(call.size() - zero.size()) != zero)) return false;
        sampled = true;
    }
    return sampled;
}

constexpr bool usesAttachmentList(unsigned count, unsigned first) {
    return count > 1 || (count == 1 && first != 0);
}

constexpr uint32_t persistentSlots(uint32_t referenced, uint32_t clearFalse, uint32_t clearTrue) {
    return referenced & clearFalse & ~clearTrue & 0xffffu;
}

constexpr uint32_t flipsAfterPass(uint32_t written, uint32_t forced, uint32_t disabled) {
    return (written | forced) & ~disabled & 0xffffu;
}

constexpr bool startOnB(uint32_t bit, uint32_t persistent, uint32_t initialized, uint32_t lastB) {
    return (bit & persistent & initialized & lastB) != 0;
}

constexpr bool canReuseHistory(uint64_t token, uint64_t previous, unsigned width, unsigned height,
                               unsigned oldWidth, unsigned oldHeight, int dimension, int oldDimension) {
    return token == previous && width == oldWidth && height == oldHeight && dimension == oldDimension;
}

// Publish these as one snapshot, only after encoding the history writer.
struct TemporalHistory {
    uint64_t token = 0;
    uint32_t serial = 0;
    unsigned width = 0, height = 0;
    int dimension = -1;
    float projection[16]{}, modelView[16]{}, camera[4]{};
    float cloudBase = 192.f;

    bool matches(uint64_t pack, uint32_t frame, unsigned w, unsigned h, int dim) const {
        return token && frame == serial + 1u &&
               canReuseHistory(pack, token, w, h, width, height, dim, dimension);
    }

    void publish(uint64_t pack, uint32_t frame, unsigned w, unsigned h, int dim,
                 const float *p, const float *v, const float *eye, float clouds) {
        token = pack;
        serial = frame;
        width = w;
        height = h;
        dimension = dim;
        std::copy_n(p, 16, projection);
        std::copy_n(v, 16, modelView);
        std::copy_n(eye, 4, camera);
        cloudBase = clouds;
    }
};

// The continuous section coordinate frame has no absolute world datum. Keep
// the layer stationary in that frame and above the highest observed solid.
inline float cloudPlane(float previous, float eyeY, float topRelative) {
    return std::max(std::max(192.f, previous), eyeY + topRelative + 32.f);
}

inline bool vertexIndex(uint32_t index, int32_t base, uint32_t count, uint32_t &out) {
    const int64_t vertex = int64_t(index) + base;
    if (vertex < 0 || vertex >= count) return false;
    out = uint32_t(vertex);
    return true;
}

// A fractional-height fluid top is distinguishable from a complete translucent
// cube. Test the projected triangle, not the section's axis-aligned bounds.
inline bool surfaceAboveEye(const float eye[3], const float p[3][3], bool fluid, float &height) {
    float minY = p[0][1], maxY = minY;
    bool fractional = false;
    for (int j = 0; j < 3; ++j) {
        for (int k = 0; k < 3; ++k)
            if (!std::isfinite(p[j][k]) || p[j][k] < 0 || p[j][k] > 16) return false;
        const float y = p[j][1];
        minY = std::min(minY, y);
        maxY = std::max(maxY, y);
        fractional |= y != std::floor(y);
    }
    if ((fluid && (!fractional || maxY - minY > 1.f)) || maxY <= eye[1]) return false;
    const float ax = p[1][0]-p[0][0], az = p[1][2]-p[0][2];
    const float bx = p[2][0]-p[0][0], bz = p[2][2]-p[0][2];
    const float x = eye[0]-p[0][0], z = eye[2]-p[0][2];
    const float det = ax*bz-az*bx;
    if (std::abs(det) < 1e-6f) return false;
    const float u = (x*bz-z*bx)/det, v = (ax*z-az*x)/det;
    if (u < 0 || v < 0 || u+v > 1) return false;
    height = p[0][1]+u*(p[1][1]-p[0][1])+v*(p[2][1]-p[0][1]);
    return eye[1] < height;
}

// A geometry pass must see a frozen copy of its own inputs, including
// reads in the vertex stage. Other reads stay on the current side.
constexpr uint32_t snapshotMask(uint32_t reads, uint32_t writes) { return reads & writes; }
constexpr bool snapshotOnB(bool currentB) { return !currentB; }

enum class DepthSource { None, Opaque, Replay, Synced, World };
constexpr DepthSource depthSource(std::string_view name, Stage stage) {
    // No hand is replayed before composition. Both exclude P10.
    if (name == "depthtex1" || name == "depthtex2") return DepthSource::Opaque;
    if (name != "depthtex0" && name != "gdepthtex") return DepthSource::None;
    if (stage == Stage::Deferred) return DepthSource::Replay;
    return stage == Stage::Composite ? DepthSource::Synced : DepthSource::World;
}

inline float shadowRadius(float distance) {
    return std::isfinite(distance) && distance > 0.0f ? distance : 128.0f;
}

// The input is the pack's world-space celestial vector including sunPathRotation.
// The shadow camera follows the player. Its view is a rotation, so the inverse
// is the transpose. Keep GL clip Z here and remap once in the shadow VS.
template <typename Shadow>
inline void makeOrthoShadowMatrices(const float sunWorld[3], float distance, Shadow &shu) {
    shu = {};
    auto normalize = [](float v[3]) {
        const float size = std::sqrt(v[0]*v[0] + v[1]*v[1] + v[2]*v[2]);
        if (!std::isfinite(size) || size <= 0.f) return false;
        for (int i = 0; i < 3; ++i) v[i] /= size;
        return true;
    };
    float lDir[3] = {sunWorld[0], sunWorld[1], sunWorld[2]};
    if (lDir[1] < 0.0f) { lDir[0] = -lDir[0]; lDir[1] = -lDir[1]; lDir[2] = -lDir[2]; }
    if (!normalize(lDir)) { lDir[0] = lDir[2] = 0.f; lDir[1] = 1.f; }
    float up[3] = {0.0f, 1.0f, 0.0f};
    if (std::fabs(lDir[1]) > 0.98f) { up[0] = 0.0f; up[1] = 0.0f; up[2] = 1.0f; }
    // right = normalize(cross(up, lDir)), newUp = cross(lDir, right)
    float right[3] = {
        up[1] * lDir[2] - up[2] * lDir[1],
        up[2] * lDir[0] - up[0] * lDir[2],
        up[0] * lDir[1] - up[1] * lDir[0]
    };
    normalize(right);
    float orthoUp[3] = {
        lDir[1] * right[2] - lDir[2] * right[1],
        lDir[2] * right[0] - lDir[0] * right[2],
        lDir[0] * right[1] - lDir[1] * right[0]
    };
    shu.shadowModelView[15] = 1.f;
    shu.shadowModelView[0] = right[0];   shu.shadowModelView[4] = right[1];   shu.shadowModelView[8]  = right[2];
    shu.shadowModelView[1] = orthoUp[0]; shu.shadowModelView[5] = orthoUp[1]; shu.shadowModelView[9]  = orthoUp[2];
    shu.shadowModelView[2] = lDir[0];    shu.shadowModelView[6] = lDir[1];    shu.shadowModelView[10] = lDir[2];
    for (int col = 0; col < 4; ++col)
        for (int row = 0; row < 4; ++row)
            shu.shadowModelViewInverse[4*col+row] = shu.shadowModelView[4*row+col];
    const float r = shadowRadius(distance), z = std::max(256.f, r);
    shu.shadowProjection[0] = shu.shadowProjection[5] = 1.f / r;
    shu.shadowProjection[10] = -1.f / z;
    shu.shadowProjectionInverse[0] = shu.shadowProjectionInverse[5] = r;
    shu.shadowProjectionInverse[10] = -z;
    shu.shadowProjection[15] = shu.shadowProjectionInverse[15] = 1.f;
}

template <typename Shadow>
inline void snapShadowToTexels(Shadow &s, const float camera[3], unsigned resolution) {
    if (!resolution || !camera) return;
    std::fill_n(s.shadowModelViewInverse + 12, 3, 0.f);
    for (int row = 0; row < 2; ++row) {
        const double step = 2.0 * s.shadowProjectionInverse[row*5] / resolution;
        if (!(step > 0)) continue;
        double projected = 0;
        for (int axis = 0; axis < 3; ++axis)
            projected += double(s.shadowModelView[4*axis+row]) * camera[axis];
        const float offset = float(projected - std::round(projected/step) * step);
        s.shadowModelView[12+row] = offset;
        for (int axis = 0; axis < 3; ++axis)
            s.shadowModelViewInverse[12+axis] -= s.shadowModelView[4*axis+row] * offset;
    }
}

// Conservative 16^3 section sphere in the camera-centered light volume.
// A skinned draw doesn't establish whether it is a first-person model.
template <typename Shadow>
inline bool visibleCaster(Route route, bool cutouts, const float center[3], const Shadow &s) {
    if (route != Route::Solid && !(route == Route::Cutout && cutouts)) return false;
    constexpr float extent = 14.f;
    for (int row = 0; row < 3; ++row) {
        float x = s.shadowModelView[12+row];
        for (int k = 0; k < 3; ++k) x += center[k]*s.shadowModelView[4*k+row];
        if (!std::isfinite(x) || std::abs(x) > std::abs(s.shadowProjectionInverse[5*row])+extent)
            return false;
    }
    return true;
}

constexpr bool useCasterMaps(bool enabled, unsigned draws, bool completed) {
    return enabled && draws != 0 && completed;
}

inline bool validCamera(const float *p) {
    return std::isfinite(p[0]) && std::isfinite(p[1]) && std::isfinite(p[2]) &&
           std::fabs(p[0]) <= 3.1e7f && std::fabs(p[1]) <= 3.1e7f && std::fabs(p[2]) <= 3.1e7f;
}

inline float luma(const float *p) {
    return 0.2126f * p[0] + 0.7152f * p[1] + 0.0722f * p[2];
}

inline double srgbDecode(double x) {
    return x <= 0.04045 ? x / 12.92 : std::pow((x + 0.055) / 1.055, 2.4);
}

// Diagnostic only. Compare matching finite, non-sky pixels in C0, before
// computing the mean, so spatial variance cannot imitate a gamma change.
struct TransferErrors {
    unsigned count = 0;
    double same = 0, square = 0, gamma22 = 0, srgb = 0;
    void add(const float *before, const float *after) {
        if (!(before[3] < 1.0f && after[3] < 1.0f)) return;
        for (int c = 0; c < 3; ++c) {
            double a = before[c], b = after[c];
            if (!std::isfinite(a) || !std::isfinite(b) || a < 0 || a > 1) continue;
            ++count;
            same += std::fabs(b - a);
            square += std::fabs(b - a*a);
            gamma22 += std::fabs(b - std::pow(a, 2.2));
            srgb += std::fabs(b - srgbDecode(a));
        }
    }
};

// The converter folds texture samplers into shared slots. Specialize only
// direct material sample calls, leaving lightmaps, LUTs, gradients, LOD
// operands and the pack's vertex/fragment binding layout unchanged.
inline size_t isolateAtlasSampler(std::string &source) {
    constexpr std::string_view token = "_mrtx_tex_gtexture";
    constexpr std::string_view sampler = "mrtx_planb_atlas_sampler";
    constexpr std::string_view include = "#include <metal_stdlib>";
    const auto header = source.find(include);
    if (header == std::string::npos || source.find(sampler) != std::string::npos) return 0;
    auto identifier = [](char c) {
        return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
               (c >= '0' && c <= '9') || c == '_';
    };
    size_t replacements = 0, pos = 0;
    while ((pos = source.find(token, pos)) != std::string::npos) {
        size_t start = pos;
        pos += token.size();
        if (start && identifier(source[start - 1])) continue;
        size_t p = source.find_first_not_of(" \t\r\n", pos);
        if (p == std::string::npos || source.compare(p, 7, ".sample") != 0) continue;
        p = source.find_first_not_of(" \t\r\n", p + 7);
        if (p == std::string::npos || source[p] != '(') continue;
        p = source.find_first_not_of(" \t\r\n", p + 1);
        if (p == std::string::npos) continue;
        size_t end = p;
        while (end < source.size() && identifier(source[end])) ++end;
        const auto comma = source.find_first_not_of(" \t\r\n", end);
        if (p == end || comma == std::string::npos || source[comma] != ',') continue;
        source.replace(p, end - p, sampler.data(), sampler.size());
        pos = p + sampler.size();
        ++replacements;
    }
    if (replacements) {
        source.insert(header + include.size(),
            "\nconstexpr metal::sampler mrtx_planb_atlas_sampler(metal::mag_filter::nearest, "
            "metal::min_filter::nearest, metal::mip_filter::linear, metal::address::clamp_to_edge);\n");
    }
    return replacements;
}

} // namespace planb
