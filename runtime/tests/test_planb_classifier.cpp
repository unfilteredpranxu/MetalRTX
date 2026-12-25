#include "../Sources/MetalRTX/MetalRTXPlanBClassifier.h"
#include <cassert>
#include <cstdio>

int main() {
    // Standard Bedrock RenderChunk in 4 MB ring buffer: 1 color + depth, 16x16 + 1024x1024.
    PlanBDrawSignature standard{};
    standard.colorAttachmentCount = 1;
    standard.hasDepth = true;
    standard.vb0Length = 4194304;
    standard.vb0Offset = 8736;
    standard.fb0Length = 4194304;
    standard.fb0Offset = 9728;
    standard.sameRingBuffer = true;
    standard.hasFt0_16x16 = true;
    standard.hasFt1_1024x1024 = true;
    standard.indexCount = 36;
    assert(classifyPlanBDraw(standard) == PLANB_MATCH_RENDER_CHUNK);

    // VV ON deferred G-buffer: 3 color attachments, 1024x1024 only.
    PlanBDrawSignature vv = standard;
    vv.colorAttachmentCount = 3;
    vv.hasFt0_16x16 = false;
    assert(classifyPlanBDraw(vv) == PLANB_SKIP_VV_MODE);

    // UI/HUD draw: no depth attachment.
    PlanBDrawSignature hud = standard;
    hud.hasDepth = false;
    assert(classifyPlanBDraw(hud) == PLANB_SKIP_NO_DEPTH);

    // Sky/Entity draw missing 16x16 or 1024x1024 texture.
    PlanBDrawSignature sky = standard;
    sky.hasFt0_16x16 = false;
    assert(classifyPlanBDraw(sky) == PLANB_SKIP_TEXTURE_MISMATCH);
    PlanBDrawSignature entity = standard;
    entity.hasFt1_1024x1024 = false;
    assert(classifyPlanBDraw(entity) == PLANB_SKIP_TEXTURE_MISMATCH);

    // Ring buffer wrong delta (fb0 - vb0 == 64).
    PlanBDrawSignature wrongDelta = standard;
    wrongDelta.fb0Offset = wrongDelta.vb0Offset + 64;
    assert(classifyPlanBDraw(wrongDelta) == PLANB_SKIP_BUFFER_MISMATCH);

    // Zero-index draw is empty.
    PlanBDrawSignature empty = standard;
    empty.indexCount = 0;
    assert(classifyPlanBDraw(empty) == PLANB_SKIP_EMPTY_DRAW);

    // Standalone non-ring buffers with sufficient lengths pass.
    PlanBDrawSignature standalone = standard;
    standalone.sameRingBuffer = false;
    standalone.vb0Length = 992;
    standalone.fb0Length = 960;
    standalone.vb0Offset = 0;
    standalone.fb0Offset = 0;
    assert(classifyPlanBDraw(standalone) == PLANB_MATCH_RENDER_CHUNK);

    // Terrain atlas size check accepts both 1024x512 (A16 JSON dump) and 1024x1024, rejects < 512.
    assert(isStandardTerrainAtlasSize(1024, 512) == true);
    assert(isStandardTerrainAtlasSize(1024, 1024) == true);
    assert(isStandardTerrainAtlasSize(512, 512) == true);
    assert(isStandardTerrainAtlasSize(256, 256) == false);
    assert(isStandardTerrainAtlasSize(1024, 256) == false);
    assert(isStandardTerrainAtlasSize(256, 1024) == false);

    // Real Standard Bedrock RenderChunk PSOs (cache=1/3/4):
    //   attr[0]: UChar4Normalized (9) @ 8, attr[1]: Half4 (27) @ 0, stride 20.
    assert(isStandardRenderChunkVertexLayout(4, 9, 8, 27, 0) == true);

    // Mismatched cache=2 PSO: [0:f9@16, 1:f12@12, 2:f27@0, 3:f19@8] MUST be rejected.
    assert(isStandardRenderChunkVertexLayout(4, 9, 16, 12, 12) == false);

    // Other invalid attribute counts / formats / offsets must be rejected.
    assert(isStandardRenderChunkVertexLayout(3, 9, 8, 27, 0) == false);
    assert(isStandardRenderChunkVertexLayout(7, 9, 8, 27, 0) == false);
    assert(isStandardRenderChunkVertexLayout(4, 9, 0, 27, 0) == false);
    assert(isStandardRenderChunkVertexLayout(4, 9, 8, 27, 4) == false);
    assert(isStandardRenderChunkVertexLayout(4, 27, 8, 9, 0) == false);

    std::printf("PLANB_CLASSIFIER_TESTS_PASS\n");
    return 0;
}
