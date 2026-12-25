# 2026-12-25_045_antigravity_planb_phase2a_live_matrices

## Metadata

- **Date:** 2026-12-25
- **Prompt number:** 045
- **Exact model / agent name:** Antigravity (remote devbox agent)
- **Task:** Plan B Phase 2A — Passive live camera matrix extraction (`u_view@0x030`, `u_modelViewProj@0x0B0`, `u_modelView@0x0F0`) and view-space sun into `FrameUniforms` (even when `Plan B Mode == OFF`)
- **Status:** completed

## Prompt Summary / Verbatim Instructions

- Branch `plan-b-gbuffers` only (`main` untouched). Commit locally; do NOT push yet.
- Step 1: Audit `MetalRTX.mm` / `MetalRTXShaders.h` / `studio/` conventions for `FrameUniforms`, `fallback70`, column-major vs row-major, NDC Z, Y-sign, `gbufferModelView` translation, and `UNIFORMS_FULL`.
- Step 2: Add passive per-frame Plan B camera capture even when `planBMode == 0` (OFF), validating all 48 floats, `u_view` 3x3 `|det| ∈ [0.90, 1.10]`, recovering `P_metal = u_modelViewProj * inv(u_modelView)`, converting to OpenGL `[-1, 1]` NDC Z, validating projection & inverse, extracting `near`/`far`.
- Step 3: Wire live Plan B matrices into `FrameUniforms` (highest priority when `!vvActive`, carrying `gbufferPreviousModelView`/`gbufferPreviousProjection`), set `mvSrc=planB` and `projSrc=planB`, recompute view-space `sunPosition`/`moonPosition`/`shadowLightPosition`/`upPosition`, keep `fallback70`/`identity` menu fallback, preserve locked ABI sizes (`PP=48, Frame=368, Ext=592, Synth=64, Shadow=256, PlanB=64`), do not touch VV Bridge.
- Step 4: Pure C++ matrix math header + thorough unit tests + full verification gate + `PROGRESS.md` + handoff log + local commit.

## Step 1 Audit Findings

- **Layout:** column-major `float[16]` (`m[col * 4 + row]`) across `MRTXExtendedUniforms`, `makePerspectiveMatrix4x4` (`fallback70`), and `tryExtractVVPerspectiveProj`.
- **NDC Z & Y-sign:**
  - `makePerspectiveMatrix4x4` (`fallback70`, `MetalRTX.mm:2458-2474`) outputs Y-up (`out[5] > 0`), right-handed `-Z` forward (`out[11] = -1`), and Metal `[0, 1]` Z terms (`far/(near-far)`, `far*near/(near-far)`) when `!reversedZ`.
  - Java shader packs (OptiFine/Iris) and `tryExtractVVPerspectiveProj` (`MetalRTX.mm:5514-5532`) expect OpenGL `[-1, 1]` NDC Z via `row2_gl = 2.0 * row2_metal - row3_metal` (Standard-Z Metal `[0, 1]`) or `row2_gl = row3_metal - 2.0 * row2_metal` (Reverse-Z Metal `[0, 1]`), verified algebraically and against live A16 `pass=3 draw=0` (`p00=0.39324`, `p11=0.56578`, `p11/p00=1.4388 ≈ 2360/1640`, `p11_persp=-1`, `near≈0.025`, infinite far).
- **`gbufferModelView`:** pure camera rotation (`translation = (0,0,0)`), right-handed `-Z` forward, column-major.
- **View-space celestial vectors:** `populateFrameAndExtendedUniforms` (`MetalRTX.mm:3158-3179`, `3244-3247`) builds row-major `colBasis[9]` from `mv`, multiplies `sunWorld` and `upWorld` via `mulBasis3x3Vec3`, normalizes, and scales `sunPosition`, `moonPosition`, `shadowLightPosition`, `upPosition` by `100.0f`.
- **Telemetry:** `UNIFORMS_FULL` (`MetalRTX.mm:3771-3804`) logs `projSrc=%s@0x%x projFallback=%d mvDet=%.3f mvSrc=%s mvFallback=%d`.

## Files Created / Modified

| Path | Action | Notes |
| --- | --- | --- |
| `runtime/Sources/MetalRTX/MetalRTXPlanBMath.h` | created | Pure C++17 double-precision 4x4 inverse/multiply, Metal→GL NDC Z, `near`/`far` extraction, `planBExtractLiveCamera` |
| `runtime/Sources/MetalRTX/MetalRTX.mm` | modified | Passive once/frame capture (works with `planBMode == 0`), `PlanBLiveCameraFrame` singletons, wired into `finishedFrame` / `populateFrameAndExtendedUniforms` / `SynthGBufferUniforms` / `UNIFORMS_FULL`, clean reset at `isWorldStart` |
| `runtime/tests/test_planb_math.cpp` | created | Unit tests for inverse precision, large translation recovery, Metal→GL Z, reverse-Z, live A16 values & infinite far, identity view, invalid rejections |
| `PROGRESS.md` | modified | Prompt 045 Phase 2A entry |
| `docs/agent_logs/2026-12-25_045_antigravity_planb_phase2a_live_matrices.md` | created | this handoff log |

## Verification (commands + real output)

```text
$ g++ -std=c++17 -Wall -Wextra -Werror runtime/tests/test_planb_classifier.cpp -o /tmp/test_planb_classifier && /tmp/test_planb_classifier && g++ -std=c++17 -Wall -Wextra -Werror runtime/tests/test_planb_math.cpp -o /tmp/test_planb_math && /tmp/test_planb_math && rm -f /tmp/test_planb_classifier /tmp/test_planb_math
PLANB_CLASSIFIER_TESTS_PASS
PLANB_MATH_TESTS_PASS

$ clang++ -std=c++17 -Wall -Wextra -Werror runtime/tests/test_planb_math.cpp -o /tmp/test_planb_math && /tmp/test_planb_math && clang++ -std=c++17 -Wall -Wextra -Werror runtime/tests/test_planb_classifier.cpp -o /tmp/test_planb_classifier && /tmp/test_planb_classifier && rm -f /tmp/test_planb_math /tmp/test_planb_classifier
PLANB_MATH_TESTS_PASS
PLANB_CLASSIFIER_TESTS_PASS

$ clang++ -std=c++17 -Wall -Wextra -Werror -I. /tmp/opencode_abi_check.cpp -o /tmp/opencode_abi_check && /tmp/opencode_abi_check && rm -f /tmp/opencode_abi_check.cpp /tmp/opencode_abi_check
ABI OK: PP=48 Frame=368 Ext=592 Synth=64 Shadow=256 PlanB=64

$ (command -v pytest >/dev/null 2>&1 && python3 -m pytest studio/tests -q) || python3 -m unittest discover -s studio/tests -v
/opt/pyenv/versions/3.12.16/bin/python3: No module named pytest
Ran 22 tests in 0.038s
OK (skipped=19)

$ compile-order + singleton + balance + git diff --check + reflection grep
ORDER OK: '#import "MetalRTXPlanBMath.h"' (line 23) < 'PlanBCameraMatrices mats{};' (line 146)
ORDER OK: 'struct PlanBLiveCameraFrame {' (line 145) < 'PlanBLiveCameraFrame &planBLiveCameraState()' (line 4805)
ORDER OK: 'bool planBCopyRecentLiveCamera(PlanBLiveCameraFrame &out);' (line 150) < 'if (planBCopyRecentLiveCamera(planBCam))' (line 7693)
ORDER OK: 'std::mutex &planBCameraMutex()' (line 4804) < 'std::lock_guard<std::mutex> lock(planBCameraMutex());' (line 5281)
ORDER OK: 'PlanBLiveCameraFrame &planBLiveCameraState()' (line 4805) < 'const PlanBLiveCameraFrame &st = planBLiveCameraState();' (line 5282)
ORDER OK: 'std::atomic<uint32_t> &planBCamLastCapturedFrame()' (line 4806) < 'const bool needCamCapture = (planBCamLastCapturedFrame()' (line 5323)
ORDER OK: 'std::atomic<uint32_t> &planBPresentFrameCounter()' (line 4797) < 'const uint32_t curFrameId = planBPresentFrameCounter()' (line 5280)
ORDER OK: 'void planBTryCaptureLiveCamera(' (line 5290) < 'planBTryCaptureLiveCamera(snap, curFrameId);' (line 5385)
ORDER OK: 'bool hasLiveNearFar = false;' (line 355) < 'frame.hasLiveNearFar' (line 3014)
SINGLETON OK: std::mutex &planBCameraMutex() { static auto *v = new std::mutex(); return *v; }
SINGLETON OK: PlanBLiveCameraFrame &planBLiveCameraState() { static auto *v = new PlanBLiveCameraFrame(); return *v; }
SINGLETON OK: std::atomic<uint32_t> &planBCamLastCapturedFrame() { static auto *v = new std::atomic<uint32_t>(0xFFFFFFFFu); return *v; }
BALANCE OK MetalRTX.mm: {'{': 1400, '}': 1400, '(': 5350, ')': 5350, '[': 2445, ']': 2445}
BALANCE OK MetalRTXPlanBMath.h: {'{': 41, '}': 41, '(': 145, ')': 145, '[': 470, ']': 470}
BALANCE OK MetalRTXShaders.h: {'{': 7, '}': 7, '(': 15, ')': 15, '[': 33, ']': 33}
git diff --check OK
id<MTLRenderPipelineReflection>: 0 matches (OK)
```

## Blockers / Risks

- This Linux VM lacks `iPhoneOS.sdk` / Apple Clang, `pytest`, and `glslang`/`spirv-cross`; final Obj-C++ compilation happens in macOS CI.
- Note from first `test_planb_math` run: float32 round-trip `invRot * rot` with `t = 789.0` had max error `3.052e-5` (0.32 ULP at 789); verified `planBInvertMat4Double` achieves `1.705e-13` (`< 1e-12`) for `t = 789.0` and `planBInvertMat4` achieves `< 1e-5f` for moderate translation `(12.34, -4.56, 7.89)`.

## Next Step

- **Prompt 046:** Audit commit diff, push `plan-b-gbuffers` when approved, build in macOS CI, and test `SEUS-Renewed-v1.0.1` (Standard Bedrock, Plan B Mode OFF) on iPad A16. Confirm `UNIFORMS_FULL` reports `projSrc=planB@0xb0 projFallback=0 mvDet=1.000 mvSrc=planB mvFallback=0`, rotating `sunPos`/`upPos` when tilting camera, and stable camera-tilt lighting.

## Commit

- Commit message: `feat(plan-b): passively capture live camera matrices into FrameUniforms`
- Push status: not pushed (command when ready: `git push origin plan-b-gbuffers`)
