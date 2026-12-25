# 2026-12-25_047_antigravity_planb_phase2b_microfix

## Metadata

- **Date:** 2026-12-25
- **Prompt number:** 047
- **Exact model / agent name:** Antigravity
- **Task:** Phase 2B micro-fix (pre-water depth discard + `0..240` lightmap band) & push `plan-b-gbuffers`
- **Status:** completed

## Prompt Summary / Verbatim Instructions

- High-level summary: Fix the underwater terrain discard bug caught during the `1ef3d5b` read-only audit, handle Minecraft's `0..240` (`light << 4`) lightmap band, confirm `planBDepthMergePSO`/`planBDepthMergeState`, run the full verification gate, commit on `plan-b-gbuffers`, and push `origin/plan-b-gbuffers`.
- Out of scope / explicitly forbidden: Never touch `main`.

## Result

- What succeeded:
  - `runtime/Sources/MetalRTX/MetalRTXShaders.h` + `runtime/Sources/MetalRTX/MetalRTX.mm`: Bound `preWaterDepthTex [[texture(2)]]` (`res.opaqueDepthTex ?: res.depthWhiteTex`, `R32Float` P09 pre-water snapshot) and `worldDepthTex [[texture(3)]]` (`res.worldDepth`, post-water depth). `planb_gbuffer_fs` reads `preWaterDepthTex.read(coord).r` when `u.passKind != 2u` (preserving entities/mobs/hand without discarding underwater terrain) and `worldDepthTex.read(coord)` when `u.passKind == 2u`.
  - `runtime/Sources/MetalRTX/MetalRTXPlanBMath.h` + `runtime/Sources/MetalRTX/MetalRTXShaders.h` + `runtime/tests/test_planb_math.cpp`: Added `0..240` lightmap band thresholds (`< 0.0003` → `65535/15`, `[0.0003, 0.005)` → `65535/240`, `> 1.001` → `/(lmMax > 15.5 ? 240 : 15)`) and unit tests for `240/65535 → 1.0`, `128/65535 → 128/240`, `20.0 → 20/240`, and `300.0 → 1.0`.
  - Verified `planBDepthMergePSO` (`colorAttachments[0].pixelFormat = MTLPixelFormatInvalid`, `depthAttachmentPixelFormat = MTLPixelFormatDepth32Float`) and `planBDepthMergeState` (`depthCompareFunction = MTLCompareFunctionAlways`, `depthWriteEnabled = YES`) at `MetalRTX.mm:1385-1412` — already exact, no edit needed.
  - Verified `res.depthWhiteTex` is `1x1 R32Float` (`1.0`).
- Phase / progress updated? [x]

## Files Created / Modified

| Path | Action | Notes |
| --- | --- | --- |
| `runtime/Sources/MetalRTX/MetalRTXPlanBMath.h` | modified | Added `0..240` band to `planBDecodeLightmapUV` |
| `runtime/Sources/MetalRTX/MetalRTXShaders.h` | modified | Split `preWaterDepthTex [[texture(2)]]` vs `worldDepthTex [[texture(3)]]` in `planb_gbuffer_fs`; matched `0..240` lightmap decode in `planb_gbuffer_vs` |
| `runtime/Sources/MetalRTX/MetalRTX.mm` | modified | Bound `res.opaqueDepthTex ?: res.depthWhiteTex` at frag tex 2 and `res.worldDepth` at frag tex 3 in `encodePlanBGBufferReplay` |
| `runtime/tests/test_planb_math.cpp` | modified | Added `240/65535`, `128/65535`, `300` tests and updated `20.0` expectation |
| `PROGRESS.md` | modified | Updated header and appended Prompt 047 |
| `docs/agent_logs/2026-12-25_047_antigravity_planb_phase2b_microfix.md` | created | This handoff log |

## Verification (commands + real output)

```text
$ g++ / clang++ -std=c++17 -Wall -Wextra -Werror runtime/tests/test_planb_classifier.cpp
PLANB_CLASSIFIER_TESTS_PASS (x2)

$ g++ / clang++ -std=c++17 -Wall -Wextra -Werror runtime/tests/test_planb_math.cpp
PLANB_MATH_TESTS_PASS (x2)

$ clang++ -std=c++17 -Wall -Wextra -Werror -I. /tmp/opencode/abi_check.cpp
ABI_OK PP=48 Frame=368 Ext=592 Synth=64 Shadow=256 PlanB=64 PlanBGBuf=32 MSL=(45076,5904,8228)

$ python3 -m unittest discover -s studio/tests -v
Ran 22 tests in 0.043s
OK (skipped=19)

$ python3 <balance check>
BALANCE_OK runtime/Sources/MetalRTX/MetalRTX.mm
BALANCE_OK runtime/Sources/MetalRTX/MetalRTXShaders.h:MSL@119
BALANCE_OK runtime/Sources/MetalRTX/MetalRTXShaders.h:MSL@1198
BALANCE_OK runtime/Sources/MetalRTX/MetalRTXShaders.h:MSL@1363
BALANCE_OK runtime/Sources/MetalRTX/MetalRTXShaders.h
BALANCE_OK runtime/Sources/MetalRTX/MetalRTXPlanBMath.h
BALANCE_OK runtime/tests/test_planb_math.cpp

$ git diff --check
(exit 0, clean)

$ rg -n "id<MTLRenderPipelineReflection>" runtime
NO id<MTLRenderPipelineReflection> matches
```

## Blockers / Risks

- Full `.mm` compile still runs on `macos-15-intel` CI (`build-runtime.yml`) after push; Linux VM lacks `iPhoneOS.sdk` and `glslang`/`spirv-cross`.

## Next Step

- **Prompt 048:** Monitor `build-runtime.yml` on `plan-b-gbuffers`, sideload on iPad A16 with `SEUS-Renewed-v1.0.1`, and inspect `PLANB_GBUF` telemetry and underwater/lightmap/normal visuals.

## Commit

- Commit message: `fix(plan-b): read pre-water depth for opaque terrain and decode 0..240 lightmap band`
- Push status: pushed to `origin/plan-b-gbuffers` (user-approved)
