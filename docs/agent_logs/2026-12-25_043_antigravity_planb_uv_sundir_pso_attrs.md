# 2026-12-25_043_antigravity_planb_uv_sundir_pso_attrs

## Metadata

- **Date:** 2026-12-25
- **Prompt number:** 043
- **Exact model / agent name:** Antigravity (remote devbox agent)
- **Task:** Fix Plan B scrambled mosaic UVs (bit-15 flag in `a_texcoord0`), `SunLit` dark `sunDir` (`[0.5, 0.5, 0.5, 0.5]` / `FogAndDistanceControl` false positives), and add 1-line `[PLAN_B_PSO]` `vertexDescriptor` attrs `0..3` log
- **Status:** completed

## Prompt Summary / Verbatim Instructions

- Live iPad A16 testing of `19124d5` confirmed `Normals` mode renders 100% pixel-perfect 3D Minecraft terrain at 60 FPS (`Hooked: 283–343 draws | PSO: OK | Cache: 4`).
- Two remaining bugs proven from live `metal_frame_dump.json` + `metalrtx_session_log.txt`:
  1. Scrambled mosaic UVs: `pass=3` vertex buffer (`stride=20`) packs a per-vertex flag in bit 15 (`0x8000` / `+0.5`) of `ushort2Normalized` `a_texcoord0`, and raw uint16 `0..15` in `a_texcoord1`. Decode in `planb_renderchunk_vs` BEFORE rasterizer interpolation.
  2. `SunLit` pitch dark: `planBResolveSunDir` logged `sunDir=(-0.577,-0.577,-0.577)` from negating `[0.5, 0.5, 0.5, 0.5]` (`lenSq=0.75`). Verify `docs/PLAN_B_STANDARD_SPEC.md` fragment layout (`0x000..0x070`), enforce strict unit-vector check `lenSq ∈ [0.90, 1.10]`, and fall back to live `sunWorld` (or `(0.30, 0.85, 0.43)` if underground/unset).
- Add 1-line `[PLAN_B_PSO]` diagnostic logging original `vertexDescriptor` attributes `0..3` (`format`, `offset`, `bufferIndex`, `stride`).
- Branch `plan-b-gbuffers` only; do NOT touch `main`; do NOT `git push`.

## Result

- Succeeded:
  - Verified against `docs/PLAN_B_STANDARD_SPEC.md` §2.3 that fragment `0x000` is `u_view` (matching live `[-4.47e-08, 0.86877358, 0.49520969, 0.0]`, camera pitch row with `w=0`, NOT `LightWorldSpaceDirection`), `0x050` is `LightWorldSpaceDirection`, and `0x060` is `GlobalRoughness` (`[0.5, 0.5, 0.5, 0.5]`).
  - `runtime/Sources/MetalRTX/MetalRTXShaders.h` (`planb_renderchunk_vs`):
    - Decoded `out.v_texcoord0 = fract(in.a_texcoord0 * 2.0);` in the vertex shader BEFORE rasterizer interpolation.
    - Decoded `out.v_lightmapUV` safely handling `ushort2Normalized` (`0..15/65535`), unnormalized `ushort2` (`0..15`), and normalized `[0,1]`, clamped to `[0.03125, 0.96875]`.
    - Confirmed `albedo = matSample * in.v_color0;` preserves Bedrock biome tint + vertex AO (alpha-test discards on `matSample.a < u.alphaRef`).
  - `runtime/Sources/MetalRTX/MetalRTX.mm`:
    - Added lock-free `planBFallbackSunX/Y/Z()` atomics initialized to normalized `(0.30, 0.85, 0.43)` and `planBUpdateFallbackSunWorld()` called once per present frame in `onFrameBoundaryPresent()` when Plan B mode is active (mirrors `MetalRTX`'s live `worldTime`/`sunAngle` formula; falls back to normalized `(0.30, 0.85, 0.43)` when underground/night/unset).
    - Updated `planBResolveSunDir`: checks `0x050` then `0x060` with strict `|raw[3]| <= 0.01f`, `lenSq ∈ [0.90, 1.10]`, and negated `sy > 0.0f` checks; otherwise uses `planBFallbackSunX/Y/Z()`.
    - Extended the single `[PLAN_B_PSO]` log line in `planBGetOrBuildPSO` to include `attrs=[0:f%lu@%lu/b%lu/s%lu ... 3:...]`.
- Skipped / host limits:
  - 19 of 22 `studio/tests` skipped because `glslang`/`spirv-cross` are absent on this VM (3 passed).
  - Full iOS `arm64` compilation requires macOS CI.
- Phase / progress updated? [x] `PROGRESS.md` updated for Prompt 043.

## Files Created / Modified

| Path | Action | Notes |
| --- | --- | --- |
| `runtime/Sources/MetalRTX/MetalRTXShaders.h` | modified | Pre-interpolation `fract(a_texcoord0 * 2.0)` and guarded `a_texcoord1` lightmap decode in `planb_renderchunk_vs` |
| `runtime/Sources/MetalRTX/MetalRTX.mm` | modified | Strict unit-vector + horizon `planBResolveSunDir`, per-present `planBUpdateFallbackSunWorld()`, `[PLAN_B_PSO]` `vertexDescriptor` attrs `0..3` diagnostic |
| `PROGRESS.md` | modified | Prompt 043 entry |
| `docs/agent_logs/2026-12-25_043_antigravity_planb_uv_sundir_pso_attrs.md` | created | this handoff log |

## Verification (commands + real output)

```text
$ g++ -std=c++17 -Wall -Wextra -Werror runtime/tests/test_planb_classifier.cpp -o /tmp/test_planb_classifier && /tmp/test_planb_classifier && rm -f /tmp/test_planb_classifier
PLANB_CLASSIFIER_TESTS_PASS

$ clang++ -std=c++17 -Wall -Wextra -Werror -I. /tmp/opencode_abi_check.cpp -o /tmp/opencode_abi_check && /tmp/opencode_abi_check && rm -f /tmp/opencode_abi_check.cpp /tmp/opencode_abi_check
ABI OK: PP=48 Frame=368 Ext=592 Synth=64 Shadow=256 PlanB=64

$ python3 -m unittest discover -s studio/tests -v
Ran 22 tests in 0.028s
OK (skipped=19)

$ numeric dry-run + balance + grep + git diff --check
Draw0: uv0=(0.00002..0.01563, 0.76562..0.78123) span=(0.01561, 0.01561) OK
Draw1: uv0=(0.12502..0.14063, 0.00002..0.01563) span=(0.01561, 0.01561) OK
Draw2: uv0=(0.03127..0.04688, 0.34377..0.35938) span=(0.01561, 0.01561) OK
Lightmap UV decode OK
sunDir validation dry-run OK
BALANCE OK MetalRTX.mm: {'{': 1384, '}': 1384, '(': 5276, ')': 5276, '[': 2421, ']': 2421}
BALANCE OK MetalRTXShaders.h: {'{': 7, '}': 7, '(': 15, ')': 15, '[': 33, ']': 33}
BALANCE OK kPlanBRenderChunkMSL: {'{': 13, '}': 13, '(': 57, ')': 57, '[': 26, ']': 26}
id<MTLRenderPipelineReflection>: 0 matches (OK)
git diff --check OK
```

## Blockers / Risks

- This Linux VM lacks `iPhoneOS.sdk` / Apple Clang and `glslang`/`spirv-cross`; final Obj-C++/MSL build occurs in macOS CI.
- Not pushed per prompt instruction and `AGENTS.md` §1.

## Next Step

- **Prompt 044:** Audit diff, push `plan-b-gbuffers` when approved, build in macOS CI, and test `Albedo` / `Normals` / `SunLit` on iPad A16 (Vibrant Visuals OFF). Capture `[PLAN_B_PSO] ... attrs=[...]` from `metalrtx_session_log.txt` for Phase 2 exact vertex format lock.

## Commit

- Commit message: `fix(plan-b): decode flagged terrain UVs, validate unit sunDir, log PSO vertex attrs`
- Push status: not pushed (command when ready: `git push origin plan-b-gbuffers`)
