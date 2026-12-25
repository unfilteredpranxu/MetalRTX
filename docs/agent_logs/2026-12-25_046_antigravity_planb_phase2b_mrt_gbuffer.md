# 2026-12-25_046_antigravity_planb_phase2b_mrt_gbuffer

## Metadata

- **Date:** 2026-12-25
- **Prompt number:** 046
- **Exact model / agent name:** Antigravity
- **Task:** Phase 2B — Dedicated 4-MRT Plan B G-Buffer Replay Pass (`MRTX_PlanBGBufferPass`)
- **Status:** completed (local commit on `plan-b-gbuffers`, not pushed)

## Prompt Summary / Verbatim Instructions

- High-level summary: Implement a dedicated 4-MRT Plan B G-buffer replay pass (`MRTX_PlanBGBufferPass`) on branch `plan-b-gbuffers` (base HEAD `8a2c279`) without mutating Bedrock's `P02`/`P03`/`P10` render passes, preserving all 6 locked uniform ABIs (`PP=48, Frame=368, Ext=592, Synth=64, Shadow=256, PlanB=64`) and zero `id<MTLRenderPipelineReflection>`.
- Key requirements:
  - Step 1 audit of `MRTX_SynthGBufferPrePass`, `colortex0..3` formats/dimensions, `gbufferContract` encodings, color space, depth wiring (`depthtex0`/`depthtex1`), pass ordering, and Standard `RenderChunk` attribute layout.
  - Passive draw recording (`PlanBRecordedDraw`, cap `4096`, `fragTex1 != nil`) when a shader pack is active on Standard Bedrock even when Plan B Debug Mode == OFF; release strong references immediately after replay / non-pack exits.
  - Dedicated 4-MRT replay pass after `MRTX_SynthGBufferPrePass` and before `composite0`: load `colortex0..3` (`RGBA16Float`), clear dedicated `Depth32Float` to `1.0`, replay Opaque/AlphaTest (`alphaRef=0.5`), copy `planBDepthTex` -> `opaqueDepthTex` (`depthtex1`, `R32Float`), replay Water/Translucent (`passKind==2`, `alphaRef=0.05`, overwriting `colortex0..3` with `blendingEnabled=NO`), and merge `min(planBDepth, worldDepth)` into `planBSyncedDepthTex` (`Depth32Float`) bound as `depthtex0`.
  - Dedicated `planb_gbuffer_vs` / `planb_gbuffer_fs` shaders writing `colortex0..3` per `gbufferContract` (including `seus_spheremap` and entity/mob/hand protection via `worldDepthTex.read`).
  - Rate-limited `PLANB_GBUF: enabled=%d draws=%u (op=%u at=%u tr=%u) skippedNoTex=%u depthSync=%d` telemetry; preserve Plan B Debug Mode (`OFF/Albedo/Normals/SunLit`).
  - Unit tests for new pure-C++ helpers, full local verification gate, commit locally on `plan-b-gbuffers` (**do NOT push**).
- Out of scope / explicitly forbidden:
  - Do NOT touch `main`, do NOT `git push`, do NOT mutate Bedrock's `P02`/`P03`/`P10` `MTLRenderPassDescriptor`, do NOT change locked uniform ABI sizes, do NOT touch VV Bridge.

## Step 1 Audit Findings

- **`colortex0..3` pool (`MRTXPackManager.mm:2549-2581`):** `MTLPixelFormatRGBA16Float`, `MTLStorageModePrivate`, sized to `res.worldColor.width x res.worldColor.height` (`renderW x renderH`, e.g. `1534x1066` at 65% or `2360x1640` at 100%); allocated lazily for slots in `pack.referencedColortexMask`.
- **`gbufferContract` fields (`MRTXPackManager.h:27-36`, `MRTXPackManager.mm:1351-1378`):** `sceneColorSlot` (`0`), `normalSlot` (`2`), `normalEncoding` (`"view_01" | "world_01" | "octahedral" | "seus_spheremap"`), `lightmapSlot` (`1`), `lightmapChannels` (`"rg" | "gb" | "ba" | "a"`), `materialSlot` (`-1` or `0..15`), `recommendedExposure` (`1.0`), `preferSoftTonemap` (`YES`).
- **Pre-existing bug found & fixed:** `normalEncodingModeFromString` in `MetalRTX.mm` did not map `"seus_spheremap"` -> `3`, and `executePackOnCommandBuffer` only applied the `SEUS-Renewed` -> `normMode = 3` override when `useVVBridge` was true. Fixed both so Standard Bedrock Plan B replay encodes true SEUS spheremap normals.
- **Color-space & MRT encodings (`MetalRTXShaders.h`):**
  - `colortex0` (`outScene`): `MRTX_SynthGBufferPrePass` passes gamma/sRGB-encoded `BGRA8Unorm` bytes directly into `RGBA16Float` (clamped `[0, 4]`); `planb_gbuffer_fs` matches identically (`clamp(matSample.rgb * in.v_color0.rgb, 0.0, 4.0)`).
  - `colortex1` (`outLightmap`): `0=rg (bl, sl, emissive, 1)`, `1=gb (0, bl, sl, 1)`, `2=ba (isWater?0.8:0, 0, sl, 1)`, `3=a (emissive, bl, isWater?1:0, sl)`.
  - `colortex2` (`outNormal`): `0=view_01`, `1=world_01`, `2=octahedral (worldN)`, `3=seus_spheremap (viewN)`.
  - `colortex3` (`outMaterial`): `matId = 6 (water) | 2 (foliage/alpha-test) | 1 (terrain)`, `matIdNorm = (matId + 0.1) / 255.0`, `smoothness = isWater ? 0.8 : (emissive > 0.1 ? 0.25 : 0.0)`, `matGreen = isWater ? sl : 0.0`.
- **Depth wiring (`MetalRTX.mm`, `studio/converter/msl_compiler.py`):**
  - `MRTX_WorldDepth` (`MTLPixelFormatDepth32Float_Stencil8`) binds as `depth2d<float>` for `depthtex0`; `planBSyncedDepthTex` (`MTLPixelFormatDepth32Float`) also satisfies `depth2d<float>` and replaces `worldDepth` when `planBDepthSynced == YES`.
  - `MRTX_OpaqueDepth` (`MTLPixelFormatR32Float`) binds as `texture2d<float>` for `depthtex1`; updated via `depthCopyPSO` (`mrtx_depth_copy_fs`) from `planBDepthTex` before water replay.
- **Pass ordering:** `MRTX_SynthGBufferPrePass` executes at `isWorldEnd` (Pass 11 boundary) inside `executePackOnCommandBuffer` before `composite0..final`. `MRTX_PlanBGBufferPass` runs right after `encodeSynthGBuffer` and before `composite0`.
- **Verified vertex attribute layout (ambiguity resolved):** Prompt Step 2C swapped `attr[0]`/`attr[1]`; live `[PLAN_B_PSO]`, `MetalRTXPlanBClassifier.h`, and `kPlanBRenderChunkMSL` confirm `attr[0]=a_color0 (UChar4Normalized/9 @ 8)`, `attr[1]=a_position (Half4/27 @ 0)`, `attr[2]=a_texcoord0 (UShort2Normalized/19 @ 12)`, `attr[3]=a_texcoord1 (UShort2Normalized/19 @ 16)`, stride `20`, `bufferIndex 1`.

## Result

- What succeeded:
  - Added pure C++17 Phase 2B helpers in `runtime/Sources/MetalRTX/MetalRTXPlanBMath.h` (`planBClassifyPassKind`, `planBDecodeLightmapUV`, `planBOrientViewNormal`, `planBEncodeOctahedral`, `planBEncodeSEUSSpheremap`, `planBDecodeSEUSSpheremap`) and comprehensive tests in `runtime/tests/test_planb_math.cpp`.
  - Added `PlanBDepthMergeOut` + `mrtx_planb_depth_hw_merge_fs` inside `kPostProcessMSL`, internal 32 B `PlanBGBufferUniforms` (`static_assert` size=32, align=16), and standalone `kPlanBGBufferMSL` (`planb_gbuffer_vs` / `planb_gbuffer_fs`) in `runtime/Sources/MetalRTX/MetalRTXShaders.h`.
  - Implemented `PlanBRecordedDraw` passive recording (cap `4096`, `fragTex1 != nil`, `skippedNoTex` tracking), `planBEnsureGBufferPSO`, `encodePlanBGBufferReplay` (4-MRT load + D32F clear, Opaque/AlphaTest replay, `depthtex1` copy via `depthCopyPSO`, Water replay overwriting `colortex0..3`, hardware `min(planBDepth, worldDepth)` merge into `planBSyncedDepthTex`), `planBMaybeEmitGBufTelemetry`, `setCullMode:`/`setFrontFacingWinding:` swizzles, full `g_planBInDrawHook` re-entrancy guards on vertex/frag/draw hooks, `normalEncodingModeFromString(@"seus_spheremap")` + unconditional `SEUS-Renewed` `normMode=3`, and cleanup on `isWorldStart` / mode switch / all non-pack exits.
- What failed or was skipped:
  - Host Linux VM lacks `iPhoneOS.sdk`/Apple Clang Obj-C++ compile, `pytest`, and `glslang`/`spirv-cross` (`studio/tests` ran `unittest`, 3 ok / 19 skipped).
- Phase / progress updated? [x]

## Files Created / Modified

| Path | Action | Notes |
| --- | --- | --- |
| `runtime/Sources/MetalRTX/MetalRTXPlanBMath.h` | modified | Added Phase 2B pure C++17 helpers (pass kind, lightmap decode, normal orient, octahedral, SEUS spheremap encode/decode) |
| `runtime/Sources/MetalRTX/MetalRTXShaders.h` | modified | Added `mrtx_planb_depth_hw_merge_fs`, internal `PlanBGBufferUniforms` (32 B), and `kPlanBGBufferMSL` |
| `runtime/Sources/MetalRTX/MetalRTX.mm` | modified | Added `MRTX_PlanBGBufferPass` resources, passive draw recording, 4-MRT replay, depth sync, cull/winding hooks, re-entrancy guards, SEUS spheremap mapping, and `PLANB_GBUF` telemetry |
| `runtime/tests/test_planb_math.cpp` | modified | Added unit tests for pass-kind classification, lightmap UV decode, normal orientation, SEUS spheremap round-trip, and octahedral bounds |
| `PROGRESS.md` | modified | Updated header and appended Prompt 046 entry |
| `docs/agent_logs/2026-12-25_046_antigravity_planb_phase2b_mrt_gbuffer.md` | created | This handoff log |

## Verification (commands + real output)

```text
$ g++ -std=c++17 -Wall -Wextra -Werror runtime/tests/test_planb_classifier.cpp -o /tmp/opencode/test_planb_classifier && /tmp/opencode/test_planb_classifier
PLANB_CLASSIFIER_TESTS_PASS

$ g++ -std=c++17 -Wall -Wextra -Werror runtime/tests/test_planb_math.cpp -o /tmp/opencode/test_planb_math && /tmp/opencode/test_planb_math
PLANB_MATH_TESTS_PASS

$ clang++ -std=c++17 -Wall -Wextra -Werror -I. /tmp/opencode/abi_check.cpp -o /tmp/opencode/abi_check && /tmp/opencode/abi_check
ABI_OK PP=48 Frame=368 Ext=592 Synth=64 Shadow=256 PlanB=64 PlanBGBuf=32 MSL=(45076,5904,7518)

$ clang++ -std=c++17 -Wall -Wextra -Werror runtime/tests/test_planb_classifier.cpp -o /tmp/opencode/test_planb_classifier_clang && /tmp/opencode/test_planb_classifier_clang
PLANB_CLASSIFIER_TESTS_PASS

$ clang++ -std=c++17 -Wall -Wextra -Werror runtime/tests/test_planb_math.cpp -o /tmp/opencode/test_planb_math_clang && /tmp/opencode/test_planb_math_clang
PLANB_MATH_TESTS_PASS

$ python3 -m unittest discover -s studio/tests -v
Ran 22 tests in 0.038s

OK (skipped=19)

$ git diff --check
(exit 0, no whitespace issues)

$ rg -n "id<MTLRenderPipelineReflection>" runtime
NO id<MTLRenderPipelineReflection> matches

$ python3 <static balance + compile-order + ARC property + shader symbol audit>
BALANCE_OK runtime/Sources/MetalRTX/MetalRTX.mm
BALANCE_OK runtime/Sources/MetalRTX/MetalRTXShaders.h:MSL@119
BALANCE_OK runtime/Sources/MetalRTX/MetalRTXShaders.h:MSL@1198
BALANCE_OK runtime/Sources/MetalRTX/MetalRTXShaders.h:MSL@1363
BALANCE_OK runtime/Sources/MetalRTX/MetalRTXShaders.h
BALANCE_OK runtime/Sources/MetalRTX/MetalRTXPlanBMath.h
BALANCE_OK runtime/tests/test_planb_math.cpp
ORDER_OK PlanBRecordedDraw ... (18/18 symbols declared strictly before use)
ARC_PROP_OK
SHADER_SYMS_OK
(Note: script's regex flagged local stack variable `std::vector<PlanBRecordedDraw> out;` inside `planBTakeRecordedDraws()`; confirmed manually via `git diff` that all new persistent C++ state uses lazy heap-allocated function-local singletons.)
```

## Blockers / Risks

- **Compile check:** Full `.mm` Objective-C++ compile requires `macos-15-intel` (`iPhoneOS.sdk`) via `.github/workflows/build-runtime.yml` after user audits and approves push.
- **Runtime behavior to verify on iPad A16:**
  1. `PLANB_GBUF: enabled=1 draws=... (op=... at=... tr=...) skippedNoTex=... depthSync=1` appears in `metalrtx_session_log.txt` with active Java pack (`SEUS-Renewed-v1.0.1` etc.).
  2. `mrtx_planb_depth_hw_merge_fs` (`[[depth(any)]]`) compiles cleanly on A16 Metal and preserves sky (`1.0`) and entities/mobs/hand depth.
  3. `colortex0..3` visual accuracy (terrain normals, foliage `matId=2`, water `matId=6` + `depthtex1` refraction/reflections, zero flicker on camera tilt).
  4. `MRTX_PlanBOpaqueDepthCopy` currently copies `planBDepthTex` directly into `opaqueDepthTex` (`depthtex1`), so entities/mobs are preserved in `depthtex0` (`planBSyncedDepthTex`) and `colortex0..3` (via `worldDepthTex.read` discard) but not merged into `depthtex1` yet.

## Next Step

- **Prompt 047:** Audit this local commit diff; once approved, push `plan-b-gbuffers` to trigger `build-runtime.yml`, sideload on iPad A16 with `SEUS-Renewed-v1.0.1`, and inspect `PLANB_GBUF` + `[PLAN_B_GBUF_PSO]` + live visuals/FPS.

## Commit

- Commit message: `feat(plan-b): add dedicated 4-MRT G-buffer replay pass (Phase 2B)`
- Push status: not pushed (awaiting user audit); exact command when approved: `git push origin plan-b-gbuffers`
