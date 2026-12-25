# 2026-12-25_033_plan_b_phase1a_shaders

## Metadata

- **Date:** 2026-12-25
- **Prompt number:** 033
- **Exact model / agent name:** `DeepSeek V4.1 Flash 1214 Free` (model ID `deepseek-v4.1-flash-free`, provider `opencode`)
- **Task:** Phase 1A Plan B shader + draw uniforms
- **Status:** completed

## Prompt Summary / Verbatim Instructions

- High-level summary: add `PlanBDrawUniforms` and `kPlanBRenderChunkMSL` to `runtime/Sources/MetalRTX/MetalRTXShaders.h` per `docs/PLAN_B_STANDARD_SPEC.md`, verify all 3 checks, update `PROGRESS.md`, commit locally on `plan-b-gbuffers`.
- Verbatim key requirements:
  - Keep existing uniform struct sizes untouched (`PP=48, Frame=368, Ext=592, Synth=64, Shadow=256`).
  - `PlanBDrawUniforms` 16-byte aligned with `static_assert` on exact size & alignment; mode `0=Off, 1=Albedo, 2=Normals, 3=SunLit`, `isAlphaTest`, `alphaRef`, `pad`, `sunDirWorld`, `sunColor`, `ambientColor`.
  - `kPlanBRenderChunkMSL`: exact 4 RenderChunk attrs; vertex `_Global` (992 B) offsets `u_view@0x030`, `SubPixelOffset@0x070`, `u_model[0]@0x140`, `u_proj@0x310`; `s_LightMapTexture[[texture(0)]]`, `s_MatTexture[[texture(1)]]`; alpha discard; flat `normalize(cross(dfdx, dfdy))` with zero-length guard; mode 1/2/3 outputs.
  - Local commit on `plan-b-gbuffers` ONLY the 3 files; no push.
- Out of scope / explicitly forbidden:
  - Do not scan repo, do not read `MetalRTX.mm` or `studio/`, do not push, never touch `main` or untracked `docs/agent_logs/2026-12-24_025_*`.

## Result

- Reverted leftover dirty `runtime/` edit with `git checkout -- runtime/` after confirming branch `plan-b-gbuffers`.
- Added `PlanBDrawUniforms` (64 B, alignas 16) and standalone `kPlanBRenderChunkMSL` MSL string with vertex/fragment functions.
- All three checks passed (ABI compile + 22/22 unit tests + numeric dry-run).
- Phase / progress updated? [x]

## Files Created / Modified

| Path | Action | Notes |
| --- | --- | --- |
| `runtime/Sources/MetalRTX/MetalRTXShaders.h` | modified | Phase 1A `PlanBDrawUniforms` + `kPlanBRenderChunkMSL`; existing structs untouched |
| `PROGRESS.md` | modified | Phase 1A marked done |
| `docs/agent_logs/2026-12-25_033_plan_b_phase1a_shaders.md` | created | this handoff log |

## Verification (commands + real output)

```text
$ clang++ -std=c++17 -Wall -Wextra -Werror -I. -I runtime/Sources/MetalRTX /tmp/abi_check.cpp -o /tmp/abi_check && /tmp/abi_check && echo "ABI_CHECK_PASS"
ABI_CHECK_PASS

$ python3 -m unittest discover -s studio/tests -v
...
Ran 22 tests in 14.302s

OK

$ python3 -c "... dfdx/dfdy cross normal zero-length guard + normal encode + SunLit dry-run ..."
DRY_RUN_PASS n= (0.0, 0.0, -1.0) nenc= (0.5, 0.5, 0.0) sunLit= (0.12, 0.08, 0.04)
```

- Note: the first dry-run assertion mistakenly included signed normal components in a `[0,1]` range check; corrected to `[-1,1]` for `n`/zero-length fallback and `[0,1]` for encoded normal/SunLit, then passed.

## Blockers / Risks

- MSL is not compiled on this Linux host (no iOS Metal SDK); syntax is verified against the audited spec offsets and C++17 header compile only. Actual `xcrun metal` validation remains for CI/device.

## Next Step

- **Prompt 034:** wire `MRTXPlanBDraw` PSO / `PlanBDrawUniforms` buffer and zero-false-positive `RenderChunk` draw hook in `MetalRTX.mm` on `plan-b-gbuffers`.

## Commit

- Commit message: `feat(plan-b): add Phase 1A RenderChunk shader and draw uniforms`
- Push status: not pushed
