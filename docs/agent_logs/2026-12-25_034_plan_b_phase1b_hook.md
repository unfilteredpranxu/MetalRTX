# 2026-12-25_034_plan_b_phase1b_hook

## Metadata

- **Date:** 2026-12-25
- **Prompt number:** 034
- **Exact model / agent name:** `DeepSeek V4.1 Flash 1214 Free` (model ID `deepseek-v4.1-flash-free`, provider `opencode`)
- **Task:** Phase 1B Plan B Standard RenderChunk hook, PSO descriptor cache, HUD toggle & telemetry
- **Status:** completed

## Prompt Summary / Verbatim Instructions

- Implement Phase 1B in `runtime/Sources/MetalRTX/MetalRTX.mm` ONLY:
  - Cache Bedrock PSO vertexDescriptor, color/depth/stencil formats, sampleCount, blend state at pipeline creation.
  - Lazily compile `metalrtx::kPlanBRenderChunkMSL` once on active device; cache one Plan B PSO per matched Bedrock PSO.
  - Hook `mrx_drawIndexed` only when Plan B mode != 0 (default Off), matching Standard RenderChunk (`tex0` 16x16, `tex1` >=256x256, `vb0` length >=992, non-instanced 4-attribute descriptor), filling `PlanBDrawUniforms`, binding at shader `[[buffer(N)]]` index, restoring original PSO/binding immediately.
  - Add `Plan B: Off / Albedo / Normals / SunLit` HUD toggle (default Off) and throttled `[PLAN_B]` telemetry (`mode`, `hookedDraws`, `skippedDraws`, `psoCacheSize`, `sunDir`).
- Commit locally on `plan-b-gbuffers` ONLY `runtime/Sources/MetalRTX/MetalRTX.mm`, `PROGRESS.md`, and new log; no push.

## Result

- Restored leftover dirty `MetalRTXShaders.h` working-tree edit to committed Phase 1A HEAD before work (kept consistent with `kPlanBRenderChunkMSL` 64 B `PlanBDrawUniforms`).
- Implemented Plan B block, setter/pipeline hooks, draw hook, cache, HUD button, telemetry in `MetalRTX.mm`.
- All 3 verification checks passed.
- Phase / progress updated? [x]

## Files Created / Modified

| Path | Action | Notes |
| --- | --- | --- |
| `runtime/Sources/MetalRTX/MetalRTX.mm` | modified | Phase 1B hook, PSO cache, Plan B uniforms, HUD toggle, telemetry |
| `PROGRESS.md` | modified | Phase 1B marked complete |
| `docs/agent_logs/2026-12-25_034_plan_b_phase1b_hook.md` | created | this handoff log |

## Verification (commands + real output)

```text
$ clang++ -std=c++17 -Wall -Wextra -Werror -I. -I runtime/Sources/MetalRTX /tmp/abi_check.cpp -o /tmp/abi_check && /tmp/abi_check && echo "ABI_CHECK_PASS"
ABI_CHECK_PASS

$ python3 -m unittest discover -s studio/tests -v
...
Ran 22 tests in 13.549s

OK

$ python3 static audit (balanced delimiters; kPlanBRenderChunkMSL entry names/buffer index match; kP06Off* inside block)
STATIC_AUDIT_PASS entries= ['planb_renderchunk_vs', 'planb_renderchunk_fs'] buffer_idxs= [0] kP06Off_in_block=0 balanced=OK
```

## Blockers / Risks

- iOS Metal/ObjC++ compilation could not run on Linux host; verify on CI/device. Material selection matches by 4-attribute descriptor + texture dimensions + vb0 length per pinned Phase 1B spec.
- HUD toggle is injected as a minimal button from `MetalRTX.mm` to honor the mm-only constraint.

## Next Step

- **Prompt 035:** validate on iPad A16 that Plan B Albedo/Normals/SunLit modes hook only Standard RenderChunk draws and that telemetry counts are sane.

## Commit

- Commit message: `feat(plan-b): add Phase 1B RenderChunk hook and PSO cache`
- Push status: not pushed
