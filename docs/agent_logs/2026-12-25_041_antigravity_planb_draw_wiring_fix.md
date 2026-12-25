# 2026-12-25_041_antigravity_planb_draw_wiring_fix

## Metadata

- **Date:** 2026-12-25
- **Prompt number:** 041
- **Exact model / agent name:** Antigravity (remote devbox agent)
- **Task:** Phase 1F — Complete Plan B Draw Wiring & End-to-End Fix
- **Status:** completed

## Prompt Summary / Verbatim Instructions

- High-level summary: fix all 3 root causes preventing Plan B from hooking Standard Bedrock 26.70 RenderChunk draws on iPad A16 (`plan-b-gbuffers` branch only; Vibrant Visuals OFF only).
- Verbatim key requirements:
  - Refactor `planBMaybeHookIndexedDraw` to support `kPlain`, `kInst`, `kInstBase` and wire it into `mrx_drawIndexed` (5-arg), `mrx_drawIndexedInst` (6-arg), and `mrx_drawIndexedInstBase` (8-arg) with exact `IMP` function pointer casts.
  - Add `thread_local bool g_planBInDrawHook = false;` RAII guard around internal `[enc setRenderPipelineState:...]`, `[enc setFragmentBytes:...]`, and `[enc setFragmentBuffer:...]` calls inside `planBMaybeHookIndexedDraw`, and bypass recording (calling `orig` directly) when active at the top of `mrx_setRenderPipelineState`, `mrx_setFragmentBytes`, and `mrx_setFragmentBuffer`.
  - Pass `((id<MTLRenderCommandEncoder>)enc).device` as fallback to `planBGetOrBuildPSO(origPSO, fallbackDevice)` so `st.device` is always set before compiling `kPlanBRenderChunkMSL`.
  - Keep all Phase 1E skip diagnostics (`[PLAN_B_SKIP]`, HUD `Skip:` line, `mrx_registerPlanBDeviceIfNeeded`) intact.
  - Audit `MetalRTXShaders.h` (`kPlanBRenderChunkMSL`) and `MetalRTX.mm` for Apple Clang Obj-C++ issues.
  - Update `PROGRESS.md` and add one handoff log.
- Out of scope: `main`, VV Bridge, files outside `runtime/Sources/MetalRTX/MetalRTX.mm`, `PROGRESS.md`, and this log.

## Result

- Succeeded:
  - Added `PlanBIndexedDrawKind` (`kPlain`, `kInst`, `kInstBase`), `thread_local bool g_planBInDrawHook = false;`, and `PlanBDrawHookGuard` RAII helper in `runtime/Sources/MetalRTX/MetalRTX.mm`.
  - Updated `planBGetOrBuildPSO(id<MTLRenderPipelineState> origPSO, id<MTLDevice> fallbackDevice)` to assign `st.device = fallbackDevice` when `!st.device && fallbackDevice`, and passed `((id<MTLRenderCommandEncoder>)enc).device` from `planBMaybeHookIndexedDraw`.
  - Refactored `planBMaybeHookIndexedDraw` to accept `kind`, `instanceCount`, `baseVertex`, `baseInstance`, guard internal encoder swap/restore calls with `PlanBDrawHookGuard`, and dispatch `orig` via exact 5-, 6-, or 8-arg function pointer signature in a `switch (kind)`.
  - Wired `planBMaybeHookIndexedDraw` into `mrx_drawIndexed`, `mrx_drawIndexedInst`, and `mrx_drawIndexedInstBase` (with `if (!orig) return;`).
  - Added `g_planBInDrawHook` fast bypass calling `orig` directly at the top of `mrx_setRenderPipelineState`, `mrx_setFragmentBuffer`, and `mrx_setFragmentBytes`.
  - Audited `kPlanBRenderChunkMSL` in `MetalRTXShaders.h` and Plan B paths in `MetalRTX.mm`: no `id<MTLRenderPipelineReflection>`, valid ARC bridging/weak-to-strong promotion, matching `snprintf`/`stringWithFormat` specifiers, balanced delimiters.
  - All Phase 1E skip diagnostics (`[PLAN_B_SKIP]`, HUD `Skip:` line, `mrx_registerPlanBDeviceIfNeeded`) preserved intact.
- Skipped / host limits:
  - 19 of 22 `studio/tests` skipped on this VM because `glslang`/`spirv-cross` are not installed (3 non-compiler tests ran and passed).
  - Full iOS `arm64` Obj-C++ compilation requires macOS CI (`macos-15-intel`).
- Phase / progress updated? [x] `PROGRESS.md` updated for Prompt 041.

## Files Created / Modified

| Path | Action | Notes |
| --- | --- | --- |
| `runtime/Sources/MetalRTX/MetalRTX.mm` | modified | `PlanBIndexedDrawKind`, `g_planBInDrawHook`/`PlanBDrawHookGuard`, `fallbackDevice` in `planBGetOrBuildPSO`, 5/6/8-arg dispatch in `planBMaybeHookIndexedDraw`, wired into all 3 indexed draw hooks, bypasses in `mrx_setRenderPipelineState`/`mrx_setFragmentBuffer`/`mrx_setFragmentBytes` |
| `PROGRESS.md` | modified | Phase 1F header and Prompt 041 summary |
| `docs/agent_logs/2026-12-25_041_antigravity_planb_draw_wiring_fix.md` | created | this handoff log |

## Verification (commands + real output)

```text
$ g++ -std=c++17 -Wall -Wextra -Werror runtime/tests/test_planb_classifier.cpp -o /tmp/test_planb_classifier && /tmp/test_planb_classifier
PLANB_CLASSIFIER_TESTS_PASS

$ clang++ -std=c++17 -Wall -Wextra -Werror -I. /tmp/opencode_abi_check.cpp -o /tmp/opencode_abi_check && /tmp/opencode_abi_check
Using /usr/bin/clang++
ABI OK: PP=48 Frame=368 Ext=592 Synth=64 Shadow=256 PlanB=64

$ python3 -m unittest discover -s studio/tests -v
Ran 22 tests in 0.036s
OK (skipped=19)

$ rg -n "planBMaybeHookIndexedDraw" runtime/Sources/MetalRTX/MetalRTX.mm
5177:bool planBMaybeHookIndexedDraw(id enc, SEL _cmd, MTLPrimitiveType t, NSUInteger count, MTLIndexType it,
6651:    if (planBMaybeHookIndexedDraw(self, _cmd, t, count, it, ib, off,
6668:    if (planBMaybeHookIndexedDraw(self, _cmd, t, count, it, ib, off,
6685:    if (planBMaybeHookIndexedDraw(self, _cmd, t, count, it, ib, off,

$ rg -n "id<MTLRenderPipelineReflection>" runtime
0 matches (OK)

$ git diff --check
git diff --check OK

$ Python delimiter/symbol audit
Delimiters: {'{': 1374, '}': 1374, '(': 5203, ')': 5203, '[': 2409, ']': 2409}
Static audit OK
```

## Blockers / Risks

- This Linux VM lacks `iPhoneOS.sdk` / Apple Clang, so final Obj-C++/MSL compilation happens in macOS CI.
- This Linux VM lacks `glslang`/`spirv-cross`, so 19 Studio conversion tests were skipped (3 passed).
- Not pushed due to `AGENTS.md` §1 rule (`NEVER git push`); user can push `plan-b-gbuffers` when ready.

## Next Step

- **Prompt 042:** Push `plan-b-gbuffers` (if desired) to trigger macOS CI build of `MetalRTX.dylib`, sideload onto iPad A16 with Vibrant Visuals OFF, and verify `Hooked: >0 draws | PSO: BUILT | Cache: >0` in the HUD and `[PLAN_B_PSO]` / `[PLAN_B]` in `metalrtx_session_log.txt`.

## Commit

- Commit message: `fix(plan-b): wire all 3 indexed draw hooks, re-entrancy guard, and device fallback`
- Push status: not pushed (per `AGENTS.md` §1: `NEVER git push`); command if desired: `git push origin plan-b-gbuffers`
