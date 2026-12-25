# 2026-12-25_052_gemini-helium-xhigh_universal_gbuffers_m5_replay

## Metadata

- **Date:** 2026-12-25
- **Prompt number:** 052
- **Exact model / agent name:** Gemini Helium (XHigh)
- **Task:** Milestone M5 — Wire `MetalRTX.mm` universal G-buffer replay, fix Standard-mode `persistentColortexMask`, and relax `s_MatTexture` atlas size check
- **Status:** completed (local commit on `universal-gbuffers`, not pushed)

## Prompt Summary / Verbatim Instructions

- Wire `runtime/Sources/MetalRTX/MetalRTX.mm` to execute compiled `format_version == 2` (`pack.isUniversalPack && pack.hasCompiledGBuffers`) geometry passes (`gbuffers_terrain`, `gbuffers_terrain_cutout`, `gbuffers_water`) directly on Bedrock 26.70's captured Plan B RenderChunk draws, fix `persistentColortexMask` (`clear=false`) in Standard Bedrock mode, relax `s_MatTexture` (`ft1`) atlas check to `width >= 512 && height >= 512`, add `UNIV_GBUF:` telemetry, and keep `format_version == 1` packs unchanged.
- Hard constraints: do NOT modify the 6 locked public uniform struct ABIs (`PP=48, Frame=368, Ext=592, Synth=64, Shadow=256, PlanB=64`), NEVER use `id<MTLRenderPipelineReflection>`, never mutate Bedrock's own `P03`/`P04`/`P10` `MTLRenderPassDescriptor`s, and do NOT push.

## Result

- What succeeded:
  - Added `res.planBDepthReadOnlyState`, `res.neutralNormalTex` (`1x1 RGBA8Unorm (128, 128, 255, 255)`), and `res.neutralSpecularTex` (`1x1 RGBA8Unorm (0, 0, 0, 0)`) on `MRTXRenderResources` in `MetalRTX.mm`.
  - Added `collectUniversalPassAttachments(...)`, `sameUniversalAttachmentLayout(...)`, `encodeUniversalGBufferReplay(...)`, and throttled `univMaybeEmitGBufTelemetry(...)` (`UNIV_GBUF: enabled=%d terrain=%u water=%u skippedNoTex=%u depthSync=%d persistMask=0x%04x`).
  - Triggered `encodeUniversalGBufferReplay` inside `executePackOnCommandBuffer` whenever `!useVVBridge && pack.isUniversalPack && pack.hasCompiledGBuffers && pack.gbuffersTerrainPass.pipelineState != nil` (bypassing `encodeSynthGBuffer` and legacy `encodePlanBGBufferReplay`):
    - Step A clears/preserves every `colortexN` in `pack.referencedColortexMask` using `colortexClearColorAtSlot:N` and honoring `persistentColortexMask` / `persistentClearedMask` / `persistentPingFlipMask` without overwriting geometry-written slots via `seedColorMask`.
    - Step B replays `passKind == 0` (`gbuffersTerrainPass`) and `passKind == 1` (`gbuffersTerrainCutoutPass ?: gbuffersTerrainPass`), splitting cutout into its own `MTLLoadActionLoad` encoder when distinct with a different attachment layout; binds vertex `[[buffer(0/1/2/3/4)]]`, fragment `[[buffer(0/1/2)]]`, samplers `[[sampler(0/1)]]` (fragment + vertex when `vertexInputSlots` non-empty), `d.tex0 ?: res.shadowWhiteTex` @ `[[texture(0)]]`, `d.tex1` @ `[[texture(1)]]`, neutral `normals`/`specular` @ `[[texture(2/3)]]`, plus safe non-aliased resolution for `inputNames[2..N]` and `vertexInputSlots`.
    - Step C runs `MRTX_PlanBOpaqueDepthCopy` (`res.planBDepthTex` → `res.opaqueDepthTex`, `depthtex1`).
    - Step D replays `passKind == 2` draws with `waterPass = pack.gbuffersWaterPass ?: pack.gbuffersTerrainPass` (`MTLLoadActionLoad` color + depth).
    - Step E runs `MRTX_PlanBDepthMerge` (`min(planBDepth, worldDepth)` → `res.planBSyncedDepthTex` for `depthtex0` `depth2d<float>`), sets `pingFlip[N] = false` + `activeColortex[N] = colortexPingA[N]` for all written slots, and regenerates mipmaps where declared/sampled.
  - Step F removed `useVVBridge &&` from both `persistentColortexMask` sites in `executePackOnCommandBuffer` so `clear=false` persists cleanly in Standard Bedrock mode.
  - Added defensive stage/layout guard in `pack.passes` loop so non-fullscreen passes can never execute as fullscreen passes.
  - Added `isStandardTerrainAtlasSize(width, height)` (`width >= 512 && height >= 512`) in `MetalRTXPlanBClassifier.h`, wired at `MetalRTX.mm` `sig.hasFt1_1024x1024`, and added `1024x512`/`1024x1024`/`512x512` accept + `< 512` reject assertions in `runtime/tests/test_planb_classifier.cpp`.
  - Note: during `edit_file`, short targets (`return YES;\n}` and `NSString *msg = ...`) temporarily duplicated blocks inside `MetalRTX.mm`; all duplicates were caught immediately and cleanly removed before verification.
- What failed or was skipped:
  - Host Linux lacks `xcrun metal` / `iPhoneOS.sdk`, so Objective-C++/Metal compilation and on-device testing require macOS CI + iPad sideloading.
- Phase / progress updated? [x]

## Files Created / Modified

| Path | Action | Notes |
| --- | --- | --- |
| `runtime/Sources/MetalRTX/MetalRTX.mm` | modified | `encodeUniversalGBufferReplay`, neutral normal/spec fallbacks, `planBDepthReadOnlyState`, `UNIV_GBUF:` telemetry, Standard-mode `persistentColortexMask`, fullscreen loop guard, `isStandardTerrainAtlasSize` call |
| `runtime/Sources/MetalRTX/MetalRTXPlanBClassifier.h` | modified | Added `isStandardTerrainAtlasSize(w, h)` (`w >= 512 && h >= 512`) |
| `runtime/tests/test_planb_classifier.cpp` | modified | Added assertions for `1024x512`, `1024x1024`, `512x512` accept and `< 512` reject |
| `PROGRESS.md` | modified | Updated header, added Prompt 052 entry, updated next step to macOS CI / iPad bring-up → M6 |
| `docs/agent_logs/2026-12-25_052_gemini-helium-xhigh_universal_gbuffers_m5_replay.md` | created | This handoff log |

## Verification (commands + real output)

```text
$ clang++ -std=c++17 -Wall -Wextra -Werror -I. /tmp/opencode/abi_check.cpp -o /tmp/opencode/abi_check && /tmp/opencode/abi_check
ABI OK: PP=48 Frame=368 Ext=592 Synth=64 Shadow=256 PlanB=64 PlanBGBuf=32

$ g++ / clang++ -std=c++17 -Wall -Wextra -Werror runtime/tests/test_planb_classifier.cpp & test_planb_math.cpp
PLANB_CLASSIFIER_TESTS_PASS
PLANB_CLASSIFIER_TESTS_PASS
PLANB_MATH_TESTS_PASS
PLANB_MATH_TESTS_PASS

$ ObjC++ balance / ARC / reflection / M5 invariant checks across all 11 files in runtime/Sources/MetalRTX/
OK MRTXPackManager.h: braces=2 parens=166 brackets=2
OK MRTXPackManager.mm: braces=348 parens=986 brackets=1055
OK MetalRTX.mm: braces=1570 parens=5942 brackets=2667
OK MetalRTXMenu.h: braces=2 parens=11 brackets=0
OK MetalRTXMenu.mm: braces=244 parens=914 brackets=901
OK MetalRTXPlanBClassifier.h: braces=6 parens=13 brackets=0
OK MetalRTXPlanBMath.h: braces=53 parens=199 brackets=491
OK MetalRTXShaders.h: braces=8 parens=20 brackets=33
OK fishhook.c: braces=41 parens=126 brackets=17
OK fishhook.h: braces=2 parens=2 brackets=2
OK MetalRTX.h: braces=1 parens=1 brackets=0
OK M5 helper symbol counts & forward decls clean (6/6)
OK zero useVVBridge gates on persistentColortexMask
OK all M5 replay, buffer, depth, fallback, and telemetry invariants present

$ python3 -m unittest discover -s studio/tests -v
Ran 30 tests in 79.179s
OK

$ git diff --check
GIT DIFF CHECK OK
```

## Blockers / Risks

- Host Linux cannot compile Objective-C++/Metal (`xcrun metal` / `iPhoneOS.sdk` absent); macOS CI build required next.
- In `encodeUniversalGBufferReplay` Step B, `gbuffers_skybasic` / `gbuffers_entities` / `shadow` are not replayed yet (M6 scope), so sky pixels in `clear=false` `colortex` slots written by `gbuffers_terrain` will be cleared only on frame 0 until M6 replays sky or selectively clears sky/color targets if needed during live testing.

## Next Step

- Build `MetalRTX.dylib` on macOS CI from `universal-gbuffers` (when user authorizes push), inject local `.ipa` via `scripts/inject_dylib.py`, and test `MakeUp-UltraFast-9.6b_universal` → `BSL_v10.1.10_universal` → `ComplementaryReimagined_r5.10.1_universal` → `SEUS-Renewed-v1.0.1_universal` on iPad A16, checking `UNIV_GBUF:` and `UNIFORMS_FULL` logs.

## Commit

- Commit message: `feat(runtime): wire universal G-buffer replay, Standard persistence, and atlas check (M5)`
- Push status: not pushed
