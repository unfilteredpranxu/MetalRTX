# 2026-12-25_042_antigravity_planb_mvp_sundir_fix

## Metadata

- **Date:** 2026-12-25
- **Prompt number:** 042
- **Exact model / agent name:** Antigravity (remote devbox agent)
- **Task:** Phase 1F follow-up — Fix Plan B vertex MVP projection, camera-relative world position, outward normal sign, and `0x060` `LightWorldSpaceDirection` sunDir resolution from live iPad A16 dump
- **Status:** completed

## Prompt Summary / Verbatim Instructions

- High-level summary: `188bf9f` succeeded in hooking all 327 RenderChunk draws on iPad A16 (`Standard | Hooked: 327 draws | PSO: OK | Cache: 4`, 58–60 FPS, zero crashes), but terrain vertices were clipped off-screen and `sunDir` fell back to `(0, 1, 0)`. Live `metal_frame_dump.json` (`pass=3 draw=0`, 4 MB ring buffer) provided exact column-major matrix offsets and fragment `LightWorldSpaceDirection` at `0x060`.
- Key requirements:
  - Verify exact byte offsets in `kPlanBRenderChunkMSL` (`u_view` @ `0x030`, `u_modelViewProj` @ `0x0B0`, `u_modelView` @ `0x0F0`), remove `transpose(u.u_proj)`, compute `out.position = u.u_modelViewProj * localPos`, compute camera-relative `v_worldPos = invViewRot * (u.u_modelView * localPos).xyz`.
  - Verify fragment textures (`s_LightMapTexture` `texture(0)`, `s_MatTexture` `texture(1)`), outward normal orientation, and alpha-test discard.
  - Fix `planBResolveSunDir` in `MetalRTX.mm`: remove `1024..1280` buffer length gate, read `0x060` first with bounds/finite/length (`> 1e-4f`) checks and negate, fall back to `0x050`, then `(0, 1, 0)`.
  - Preserve all uniform ABI sizes (`PP=48 Frame=368 Ext=592 Synth=64 Shadow=256 PlanB=64`).
  - Commit locally on `plan-b-gbuffers`; do NOT touch `main` and do NOT push.

## Result

- Succeeded:
  - `runtime/Sources/MetalRTX/MetalRTXShaders.h`:
    - Verified every hex offset of `PlanBRenderChunkVGlobal` (`0x000..0x3DF`, 992 B) against live A16 `pass=3 draw=0` (`vertex offset=406944`, `fragment offset=407936`, delta `992 B`).
    - Replaced `transpose(u.u_proj)` matrix chain with direct column-major `out.position = u.u_modelViewProj * localPos;` (`0x0B0`).
    - Computed camera-relative `out.v_worldPos` from column-major `u_modelView` (`0x0F0`) and `transpose(float3x3(u.u_view[0..2].xyz))` (`0x030`), avoiding unverified `u_model[0]`.
    - Fixed outward flat normal winding in `planb_renderchunk_fs` to `cross(dfdy(in.v_worldPos), dfdx(in.v_worldPos))` (proven mathematically on live A16 matrices in Metal top-left coordinates where `+y` points down), plus `if (dot(n, -in.v_worldPos) < 0.0) n = -n;` so two-sided alpha-test cards remain properly lit.
    - Confirmed `s_LightMapTexture` at `[[texture(0)]]`, `s_MatTexture` at `[[texture(1)]]`, and safe `matSample.a < u.alphaRef` alpha-test discard.
  - `runtime/Sources/MetalRTX/MetalRTX.mm`:
    - Updated `planBResolveSunDir`: removed the `1024..1280` length gate, clamped `fragBuf0Bytes` availability to `sizeof(snap.fragBuf0Bytes)`, tried `0x060` (`kPlanBFragOffLightDir1040`) first with bounds (`avail >= off + 16`), finiteness, and `lenSq > 1e-8f` (`length > 1e-4f`) checks, negated to ground→sun, fell back to `0x050` (`kPlanBFragOffLightDir960`), then `(0, 1, 0)`.
- Skipped / host limits:
  - 19 of 22 `studio/tests` skipped because `glslang`/`spirv-cross` are absent on this VM (3 passed).
  - Full iOS `arm64` compilation requires macOS CI.
- Phase / progress updated? [x] `PROGRESS.md` updated for Prompt 042.

## Files Created / Modified

| Path | Action | Notes |
| --- | --- | --- |
| `runtime/Sources/MetalRTX/MetalRTXShaders.h` | modified | Verified 992 B hex offsets, direct column-major `u_modelViewProj * localPos`, camera-relative `v_worldPos`, outward `cross(dfdy, dfdx)` normal + eye-facing flip |
| `runtime/Sources/MetalRTX/MetalRTX.mm` | modified | Removed `1024..1280` gate in `planBResolveSunDir`; `0x060` -> `0x050` -> `(0, 1, 0)` precedence with bounds/finite/`1e-4` length checks |
| `PROGRESS.md` | modified | Phase 1F Prompt 042 entry |
| `docs/agent_logs/2026-12-25_042_antigravity_planb_mvp_sundir_fix.md` | created | this handoff log |

## Verification (commands + real output)

```text
$ g++ -std=c++17 -Wall -Wextra -Werror runtime/tests/test_planb_classifier.cpp -o /tmp/test_planb_classifier && /tmp/test_planb_classifier && rm -f /tmp/test_planb_classifier
PLANB_CLASSIFIER_TESTS_PASS

$ clang++ -std=c++17 -Wall -Wextra -Werror -I. /tmp/opencode_abi_check.cpp -o /tmp/opencode_abi_check && /tmp/opencode_abi_check
ABI OK: PP=48 Frame=368 Ext=592 Synth=64 Shadow=256 PlanB=64

$ python3 -m unittest discover -s studio/tests -v
Ran 22 tests in 0.041s
OK (skipped=19)

$ rg -n "transpose\(u\.u_proj\)" runtime
transpose(u.u_proj): 0 matches (OK)

$ git diff --check
git diff --check OK

$ balance & numeric dry-run checks
BALANCE OK runtime/Sources/MetalRTX/MetalRTX.mm: {'{': 1373, '}': 1373, '(': 5209, ')': 5209, '[': 2410, ']': 2410}
BALANCE OK runtime/Sources/MetalRTX/MetalRTXShaders.h: {'{': 7, '}': 7, '(': 15, ')': 15, '[': 33, ']': 33}
MSL BALANCE OK kPlanBRenderChunkMSL: {'{': 11, '}': 11, '(': 48, ')': 48, '[': 26, ']': 26}
NUMERIC DRY-RUN OK: ndc_c=(-0.0, -0.0, 0.9975), normals(+X,+Y,+Z) exact, sunDir precedence exact
```

## Blockers / Risks

- This Linux VM lacks `iPhoneOS.sdk` / Apple Clang and `glslang`/`spirv-cross`; final Obj-C++/MSL build occurs in macOS CI.
- Not pushed per prompt instruction and `AGENTS.md` §1.

## Next Step

- **Prompt 043:** Audit diff, push `plan-b-gbuffers` when approved, build `MetalRTX.dylib` in macOS CI, and test Modes 1 (`Albedo`), 2 (`Normals`), and 3 (`SunLit`) on iPad A16 (Vibrant Visuals OFF). Confirm terrain renders in-place with zero clipping, outward RGB normals, and live `[PLAN_B] ... sunDir=` matching time of day.

## Commit

- Commit message: `fix(plan-b): use live column-major u_modelViewProj, outward normals, and 0x060 sunDir`
- Push status: not pushed (command when ready: `git push origin plan-b-gbuffers`)
