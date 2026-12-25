# 2026-12-25_051_gemini-helium-xhigh_universal_gbuffers_m4_pack_manager

## Metadata

- **Date:** 2026-12-25
- **Prompt number:** 051
- **Exact model / agent name:** Gemini Helium (XHigh)
- **Task:** Milestone M4 — `MRTXPackManager.h/.mm` universal `format_version == 2` loader, exact `colortex0..15` `MTLPixelFormat` pool, and geometry vertex+fragment PSO compilation
- **Status:** completed (local commit on `universal-gbuffers`, not pushed)

## Prompt Summary / Verbatim Instructions

- Upgrade `runtime/Sources/MetalRTX/MRTXPackManager.h` and `MRTXPackManager.mm` so `MetalRTX.dylib` loads `format_version == 2` (`runtime_target == "universal"`) packs, allocates `colortex0..15` with exact declared `MTLPixelFormat`s, and compiles real Metal vertex+fragment PSOs for `gbuffers_*` (and `shadow`) geometry stages while keeping `format_version == 1` packs 100% backward-compatible.
- Hard constraints: do NOT modify the 6 locked public uniform struct ABIs (`PP=48, Frame=368, Ext=592, Synth=64, Shadow=256, PlanB=64`), NEVER use `id<MTLRenderPipelineReflection>`, do NOT wire `MetalRTX.mm` draw execution yet (that is M5), and do NOT push.

## Result

- What succeeded:
  - Mapped all 13 `manifest.json` `colortex_formats` strings (`r8`, `rg8`, `rgba8`, `rgba8_snorm`, `bgra8`, `r16f`, `rg16f`, `rgba16f`, `r32f`, `rg32f`, `rgba32f`, `rgb10_a2`, `r11f_g11f_b10f`) to exact `MTLPixelFormat` values (fallback and legacy `format_version == 1` remain `MTLPixelFormatRGBA16Float`).
  - Added universal pack metadata on `MRTXCompiledPack`: `colortexFormats[16]`, `colortexClearColors[16]` (with `colortexFormatAtSlot:`/`colortexClearColorAtSlot:` helpers), `colortexClearMask`, `colortexMipmapsMask`, `shadowResolution`, `shadowDistance`, `sunPathRotation`, `shadowHardwareFiltering0/1`, `formatVersion`, `isUniversalPack`, `hasCompiledGBuffers`, `geometryPasses`, and quick-lookup pointers (`gbuffersTerrainPass`, `gbuffersTerrainCutoutPass`, `gbuffersWaterPass`, `gbuffersEntitiesPass`, `gbuffersSkyBasicPass`, `shadowPass`).
  - Added universal pass metadata on `MRTXCompiledPass`: `stage`, `sourceProgram`, `vertexFunctionName`, `vertexLayout`, `vertexInputSlots`, `isVoidFragment`, `blendEnabled`, `blendSrcRGB`, `blendDstRGB`, `blendSrcAlpha`, `blendDstAlpha`, `hasAlphaTest`, `alphaTestRef`, `depthWriteEnabled`, `cullMode`, `flipBuffersMask`.
  - Generalized `parseMRTColorSlotsFromSource` to inspect the actual fragment return type (`void`, `float4`, `MRTXFragOut`, `<pass>_frag_out`, `<pass>_MRTOut`) so geometry void passes emit 0 color attachments and MRT geometry passes bind exact `[[color(N)]]` slots.
  - Updated `ensureTargetsForCompiledPack` to allocate `colortexPingA/B[0..15]` with exact `colortexFormats[i]`, recreate targets if resolution or any slot's format changes, and avoid mipmap allocation on non-filterable 32F formats.
  - Kept `compiled.passes` strictly fullscreen (`deferred*`/`composite*`/`final`) so `MetalRTX.mm` never accidentally runs `gbuffers_*`/`shadow` as fullscreen passes; stored compiled `shadow`/`gbuffers_*` PSOs in `compiled.geometryPasses` using the verified Bedrock 26.70 `RenderChunk` `MTLVertexDescriptor` (attrs `0..3`, stride `20`, `bufferIndex = 1`), `Depth32Float`, exact per-attachment `colortexFormats[N]`, per-buffer blend overrides (guarded against non-blendable 32F targets), `MTLBinaryArchive` caching, and `[MetalRTX] Universal GBuffer PSO:` logging.
  - Cleared `geometryPasses` and all 6 quick-lookup pointers on pack switch / Built-in reset to prevent GPU retention on 6 GB iPad A16.
  - Kept `geomWrittenMask` separate from fullscreen `writtenSoFarMask` so `seedColorMask` stays safe until M5 executes geometry replay.
- What failed or was skipped:
  - `MetalRTX.mm` intentionally untouched (M5 scope).
  - Host Linux lacks `xcrun metal` / `iPhoneOS.sdk`, so Apple Metal MSL compilation of `MRTXPackManager.mm` and the 4 prepared packs happens on macOS CI / iPad.
- Phase / progress updated? [x]

## Files Created / Modified

| Path | Action | Notes |
| --- | --- | --- |
| `runtime/Sources/MetalRTX/MRTXPackManager.h` | modified | Added M4 universal properties & ivars on `MRTXCompiledPass` and `MRTXCompiledPack` (all ARC-safe) |
| `runtime/Sources/MetalRTX/MRTXPackManager.mm` | modified | 13 pixel formats, blend/cull/clearColor/shadow parsing, RenderChunk `MTLVertexDescriptor`, generalized `parseMRTColorSlotsFromSource`, geometry PSO compilation into `geometryPasses`, exact format-matched `colortexPingA/B[0..15]` pool |
| `PROGRESS.md` | modified | Updated header, added Prompt 051 entry, updated next step to M5 |
| `docs/agent_logs/2026-12-25_051_gemini-helium-xhigh_universal_gbuffers_m4_pack_manager.md` | created | This handoff log |

## Verification (commands + real output)

```text
$ clang++ -std=c++17 -Wall -Wextra -Werror -I. /tmp/opencode/abi_check.cpp -o /tmp/opencode/abi_check && /tmp/opencode/abi_check
ABI OK: PP=48 Frame=368 Ext=592 Synth=64 Shadow=256 PlanB=64 PlanBGBuf=32

$ g++ / clang++ -std=c++17 -Wall -Wextra -Werror runtime/tests/test_planb_classifier.cpp & test_planb_math.cpp
PLANB_CLASSIFIER_TESTS_PASS
PLANB_CLASSIFIER_TESTS_PASS
PLANB_MATH_TESTS_PASS
PLANB_MATH_TESTS_PASS

$ ObjC++ delimiter/ARC/compile-order/reflection/dry-run audit
OK balance/ARC/zero-id-refl: runtime/Sources/MetalRTX/MRTXPackManager.h (2 braces, 166 parens, 2 brackets)
OK balance/ARC/zero-id-refl: runtime/Sources/MetalRTX/MRTXPackManager.mm (348 braces, 986 parens, 1055 brackets)
OK balance/ARC/zero-id-refl: runtime/Sources/MetalRTX/MetalRTX.mm (1485 braces, 5697 parens, 2537 brackets)
OK all 13 pixel formats mapped in MRTXPackManager.mm
OK RenderChunk MTLVertexDescriptor matches live A16 layout
OK dry-run BSL_v10.1.10_universal.mclpack: fs=11, geom_color=10, geom_void=1
OK dry-run ComplementaryReimagined_r5.10.1_universal.mclpack: fs=9, geom_color=10, geom_void=1
OK dry-run MakeUp-UltraFast-9.6b_universal.mclpack: fs=5, geom_color=11, geom_void=1
OK dry-run SEUS-Renewed-v1.0.1_universal.mclpack: fs=8, geom_color=12, geom_void=0
OK helper compile-order (9/9 defined before first use)
OK zero file-scope std:: globals in MRTXPackManager.mm
OK zero id<MTLRenderPipelineReflection> across runtime/
OK all 33 new M4 properties declared in MRTXPackManager.h

$ python3 -m unittest discover -s studio/tests -v
Ran 30 tests in 41.107s
OK

$ git diff --check
GIT DIFF CHECK OK
```

## Blockers / Risks

- Host Linux cannot compile Objective-C++/Metal (`xcrun metal` / `iPhoneOS.sdk` absent); macOS CI build required to verify ObjC++ compilation and on-device Metal PSO creation.
- `gbuffers_entities` / `gbuffers_skybasic` / `gbuffers_clouds` currently reuse the `RenderChunk` `MTLVertexDescriptor` (matching M2/M3 generated MSL attributes `0..3`); dedicated 5-attr Actor and 3-attr Sky descriptors land in M6.

## Next Step

- **Prompt 052 (Milestone M5):** Wire `MetalRTX.mm` Plan B RenderChunk replay passes to execute `pack.gbuffersTerrainPass` / `gbuffersWaterPass` from `pack.geometryPasses` directly into `colortexPingA/B[N]`, binding `buffer(0)` (`_Global`), `buffer(1)` (vertex stream), `buffer(2/3/4)` (`fu`/`eu`/`shu`), `texture(0/1)` (`lightmap`/`gtexture`), and `vertexInputSlots`, respecting `colortexClearMask`, `colortexClearColors`, `flipBuffersMask`, blend, depth-write, and cull state.

## Commit

- Commit message: `feat(runtime): load universal v2 manifests, exact colortex formats, and geometry PSOs (M4)`
- Push status: not pushed
