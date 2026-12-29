// MetalRTXPlanBClassifier.h — pure C++17 Plan B draw classifier (no Obj-C/Metal imports).
#ifndef METALRTX_PLANB_CLASSIFIER_H
#define METALRTX_PLANB_CLASSIFIER_H

#include <stdint.h>

struct PlanBDrawSignature {
    uint32_t colorAttachmentCount;
    bool hasDepth;
    uint64_t vb0Length;
    uint64_t vb0Offset;
    uint64_t fb0Length;
    uint64_t fb0Offset;
    bool sameRingBuffer;
    bool hasFt0_16x16;
    bool hasFt1_1024x1024; // true when s_MatTexture terrain atlas matches >= 512x512 (e.g. 1024x512 or 1024x1024)
    uint32_t indexCount;
};

static inline bool isStandardTerrainAtlasSize(uint64_t width, uint64_t height) {
    return (width >= 512 && height >= 512);
}

enum PlanBMatchResult {
    PLANB_MATCH_RENDER_CHUNK = 0,
    PLANB_SKIP_VV_MODE,
    PLANB_SKIP_NO_DEPTH,
    PLANB_SKIP_TEXTURE_MISMATCH,
    PLANB_SKIP_BUFFER_MISMATCH,
    PLANB_SKIP_EMPTY_DRAW
};

static inline PlanBMatchResult classifyPlanBDraw(const PlanBDrawSignature& s) {
    if (s.indexCount == 0) return PLANB_SKIP_EMPTY_DRAW;
    if (s.colorAttachmentCount >= 2) return PLANB_SKIP_VV_MODE;
    if (s.colorAttachmentCount != 1 || !s.hasDepth) return PLANB_SKIP_NO_DEPTH;
    if (!s.hasFt0_16x16 || !s.hasFt1_1024x1024) return PLANB_SKIP_TEXTURE_MISMATCH;
    // Works with Bedrock 4 MB ring buffers (length == 4194304) and standalone buffers.
    if (s.vb0Offset > s.vb0Length || s.vb0Length - s.vb0Offset < 992 ||
        s.fb0Offset > s.fb0Length || s.fb0Length - s.fb0Offset < 960) return PLANB_SKIP_BUFFER_MISMATCH;
    if (s.sameRingBuffer) {
        if (s.fb0Offset <= s.vb0Offset) return PLANB_SKIP_BUFFER_MISMATCH;
        const uint64_t delta = s.fb0Offset - s.vb0Offset;
        // Live Standard dump delta is 992 bytes; accept [960, 1280].
        if (delta < 960 || delta > 1280) return PLANB_SKIP_BUFFER_MISMATCH;
    }
    return PLANB_MATCH_RENDER_CHUNK;
}

static inline bool isStandardRenderChunkVertexLayout(uint32_t attrCount,
                                                     uint32_t attr0Format,
                                                     uint64_t attr0Offset,
                                                     uint32_t attr1Format,
                                                     uint64_t attr1Offset) {
    // Live A16 [PLAN_B_PSO] proved all 3 real Standard Bedrock RenderChunk PSOs
    // (Opaque, AlphaTest, Transparent) share:
    //   attr[0]: UChar4Normalized (9) @ offset 8
    //   attr[1]: Half4 (27) @ offset 0
    //   attr[2]: UShort2Normalized (19) @ offset 12
    //   attr[3]: UShort2Normalized (19) @ offset 16 (stride 20, bufferIndex 1)
    // Rejects mismatched cache=2 [0:f9@16, 1:f12@12, 2:f27@0, 3:f19@8].
    return (attrCount == 4 &&
            attr0Format == 9 && attr0Offset == 8 &&
            attr1Format == 27 && attr1Offset == 0);
}

static inline bool planBMatchesStream(uint64_t stride, uint32_t indexMask,
                                      uint32_t uv0Format, uint64_t uv0Offset,
                                      uint32_t uv1Format, uint64_t uv1Offset) {
    return stride == 20 && indexMask == 0xf &&
           uv0Format == 19 && uv0Offset == 12 && uv1Format == 19 && uv1Offset == 16;
}

// Standard opaque actor stream. Use the vertex descriptor, not skin size,
// index count, PSO address or a model-specific hash.
struct PlanBAttribute {
    uint32_t format;
    uint64_t offset;
    uint64_t buffer;
};

inline bool planBActorStream(uint32_t count, uint64_t stride, const PlanBAttribute *attrs) {
    constexpr uint32_t format[] = {9, 13, 12, 27, 19};
    constexpr uint64_t offset[] = {16, 20, 12, 0, 8};
    if (count != 5 || stride != 24 || !attrs) return false;
    for (unsigned i = 0; i < 5; ++i)
        if (attrs[i].format != format[i] || attrs[i].offset != offset[i] || attrs[i].buffer != 1)
            return false;
    return true;
}

struct PlanBActorVertex {
    uint16_t position[4];
    uint16_t uv[2];
    int8_t normal[4];
    uint8_t color[4];
    uint16_t indices[2];
};
static_assert(sizeof(PlanBActorVertex) == 24, "Actor stream stride changed");

#endif /* METALRTX_PLANB_CLASSIFIER_H */
