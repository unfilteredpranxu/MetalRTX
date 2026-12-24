# Agent Log 027 — MetalRTX v0.7.3: Real VV Lit HDR Bridge, Live Matrices, Clean Seeding & UI Fix

- **Date:** 2026-12-24
- **Model:** Antigravity (exact model string not exposed in runtime prompt)
- **Branch:** `main` (base commit `178c500`)
- **Result:** Complete & locally committed (not pushed; Pond OS lacks `swift`/`xtool`/`xcrun` for ARM64 iOS `.dylib` compilation)

## Prompt Summary

Implement **`MetalRTX v0.7.3` (Phase 2A)** strictly inside `runtime/Sources/MetalRTX/` (+ `PROGRESS.md` and this log), leaving `studio/` and `[Standard]` mode untouched and preserving `PP=48 Frame=368 Ext=592 Synth=64`:
1. Always copy final full-res pre-blit VV HDR (`P74` `RG11B10Float`) into `res.vvLitHDRTex` every `[VV Active]` frame and feed it into `MRTX_VVGBufferBridge` (`o0` = guarded `vvLitHDR` with albedo fallback; `o1` = per-pixel `skyLight` `[0.05..1.0]` / `1.0` sky + conservative warm-excess `blockLight` `[0..1]`), logging `o0`/`o1` min/max/avg stats.
2. Stop `MRTX_SeedLive_C*` pollution on non-contract `colortex` slots in `[VV Active]` mode (clear them to `(0, 0, 0, 0)` via `MRTX_Clear_C*`), leaving `[Standard]` mode untouched.
3. Extract live `-camPos` from `P43 fragBuf[0][4..6]` (sanity-checked against `[20..21]` = `gbufW/gbufH` ±2px), scan `P06 vertexBuf[0..3]` & `P43 fragBuf[0..2]` for validated `Projection` (with Metal `[0,1]` std-Z / rev-Z → OpenGL `[-1,1]` conversion) and non-identity orthonormal 3×3 `ModelView` rotation, plus emit a one-shot 128-float `[VV_BUF_PROBE]` dump on the first active VV frame and `Dump Frame`.
4. Fix Performance tab `Time Override` label clipping/overlap (`MetalRTXMenu.mm`).
5. Bump version to `v0.7.3`, verify static audit + `clang++` ABI check, update `PROGRESS.md`, write this log, and commit locally on `main` (no push).

## Files Changed

- `runtime/Sources/MetalRTX/MetalRTXShaders.h` (`+33/-17`):
  - Bumped comments to `v0.7.3`.
  - Upgraded `mrtx_vv_gbuffer_bridge_frag` to accept `texture2d<float> vvLitHDR [[texture(5)]]` with `hasLitHDR = mvRows[2].w` flag (keeps `MRTXSynthGBufferUniforms` `64 B` and `mvRows` `48 B` unchanged).
  - Outputs finite clamped `cleanLit` (`[0, 65000]`) to `o0` (`scene`, albedo fallback when `hasLitHDR <= 0.5`).
  - Sets `isSky = (dOpaque >= 0.9999)` (`sl=1.0, bl=0.0`) and computes per-pixel `ratio = clamp(luma(cleanLit) / max(luma(cleanAlbedo), 0.02), 0.0, 2.0)`, `sl = clamp(0.05 + 0.95 * smoothstep(0.04, 1.25, ratio), 0.05, 1.0)`, and warm-excess `bl = clamp(max((cleanLit.r - cleanLit.b) - (cleanAlbedo.r - cleanAlbedo.b) * ratio, 0.0) * 1.4, 0.0, 1.0)` for `o1` (`lm`).
- `runtime/Sources/MetalRTX/MetalRTX.mm` (`+408/-49`):
  - Added `#include <cstdio>`, bumped header/banner/`NSLog` to `v0.7.3`, renamed `vvLitHDRCopyTex` → `vvLitHDRTex` (copied every `[VV Active]` frame in `vvMaybeRunOnP71End()`, cleared only when `!wasVV`).
  - Bound `vvLitHDRTex` at `[[texture(5)]]` in `encodeVVGBufferBridge()` with `mvRows[11] = (res.vvLitHDRTex != nil) ? 1.0f : 0.0f`.
  - Added `[VV_BRIDGE_STATS]` line inside probe completion handler for `vv_gbuffer_bridge` `o0:` / `o1:` showing `avg`, `minRGB`, `maxRGB`, `sky`, and `terr`.
  - Gated `MRTX_SeedLive_C*` behind `!useVVBridge`; in VV mode, non-contract referenced `colortex` slots clear to `(0.0, 0.0, 0.0, 0.0)` via `MRTX_Clear_C*` (and `[Standard]` mode stays identical).
  - Added `vvP06EncoderPtr()`, `vvBufDumpRequested()`, `vvBufProbeMutex()`, `vvBufProbeData()`, `VVBufferProbeDump` (with `diagLoggedMask` dedup per slot), `hasLiveCamPos`/`liveCamPos` on `ActiveWorldFrame`, `tryExtractVVPerspectiveProj()`, `tryExtractVVOrthonormalRot3x3()`, `inspectVVUniformBuffer()` (called from `mrx_setVertexBuffer*` on `P06` slots `0..3` and `mrx_setFragmentBuffer*` on `P43` slots `0..2`), and `flushVVBufferProbeAsync()` (`[VV_BUF_PROBE]` 128 floats in 8-float rows + `MatrixMatch` notes).
  - Wired `liveCamPos`, `liveViewProj`/`liveInvViewProj`, and `liveCamBasis` into `populateFrameAndExtendedUniforms()` and logged `vvCamLive=%d` + VV-accurate `mvFallback` in `[UNIFORMS_FULL]`.
  - Caught & fixed a real sign bug in `tryExtractVVPerspectiveProj()` during host unit testing: right-handed Metal standard-Z `[0,1]` has `m[11]<0, m[10]<0, m[14]<0`, so `m[14]*m[11] > 0` (not `< 0`). Updated to explicitly distinguish RH/LH Metal standard-Z (`m[14]/m[11] < 0.045` for RH) and reverse-Z (`|m[10]| < 0.05 && m[14] > 0`).
- `runtime/Sources/MetalRTX/MetalRTXMenu.mm` (`+56/-14`), `MetalRTXMenu.h` (`+1/-1`), `MRTXPackManager.h` (`+1/-1`), `MRTXPackManager.mm` (`+2/-2`):
  - Bumped all version strings to `v0.7.3`.
  - Wrapped `perfTab` inside `perfScrollView` (`UIScrollView`, `perfMatchH` at `UILayoutPriorityDefaultHigh`, low vertical compression resistance) and added `UILayoutPriorityRequired` vertical hugging & compression resistance, trailing anchors, and `6pt` label-to-segment padding (`spacing = 10pt`) on `Render Scale`, `Weather Override`, `Time Override`, `VV Debug View`, and `Dimension Override` so `Time Override` never clips or overlaps.
- `PROGRESS.md`: updated active phase, last updated, Prompt 027 device-test note, added Prompt 028 checklist, updated Exact Next Step.

## Verification Output

- `clang++ -std=c++17 -Wall -Wextra -Werror` ABI check: **`ABI OK: PP=48 Frame=368 Ext=592 Synth=64`**
- Host `clang++ -std=c++17 -Wall -Wextra -Werror` unit test (verbatim `invertMatrix4x4` + `tryExtractVVPerspectiveProj` + `tryExtractVVOrthonormalRot3x3` extracted from `MetalRTX.mm`):
  - `Test1 StdZ: colMajor,MetalStdZ->GL,diag=(0.992,1.428,-1.000,-0.050)`
  - `Test2 RevZ: colMajor,MetalRevZ->GL,diag=(0.992,1.428,-1.000,-0.050)`
  - `Test3 RowGL: rowMajor,GL[-1,1],diag=(0.992,1.428,-1.000,-0.050)`
  - **`MATRIX TESTS PASSED (4/4)`** (initial run failed `Test1 StdZ` `rc=2`, catching the Metal std-Z sign bug fixed above)
- `MetalRTXSettingsSnapshot fields=16 init_items=16`
- `copyFromTexture calls in code (1): ['[blit copyFromTexture:tex']` (staging-buffer probe only)
- **`AUDIT PASSED: 0 errors across 6 runtime files`** (zero stale `v0.7.2`/`v0.7.1`/`v0.7.0`, balanced delimiters including embedded MSL, `bad_globals=0`, zero ARC-banned properties, zero bare `typeof(`, zero forbidden UI/jailbreak tokens, `vvLitHDRCopyTex` removed, `studio/` diff empty)
- Runtime `git diff --numstat`: total `+501/-84` across 6 files.

## Blockers

- **Pond OS local toolchain:** `swift`, `xtool`, and `xcrun`/`iPhoneOS.sdk` are not installed on Pond OS, so full `arm64-apple-ios` `.dylib` compilation and Apple Metal compilation of updated `mrtx_vv_gbuffer_bridge_frag` must run in GitHub Actions (`.github/workflows/build-runtime.yml`, `macos-15-intel`).
- **Not pushed:** Per prompt instructions, commit remains local on `main` until user pushes.
- **Note on untracked file:** pre-existing `docs/agent_logs/2026-12-24_025_muse-ember-1.1-free_reconvert_5packs_studio_v053.md` was left untouched.

## Exact Next Step

1. Push `main` (when ready) so CI builds `MetalRTX.dylib` **`v0.7.3`** on `macos-15-intel`.
2. Inject `build/MetalRTX-v0.7.3.ipa` and transfer via LocalSend → LiveContainer alongside the 5 `.mclpack.zip` bundles in `build/converted/`.
3. Test `MakeUp-UltraFast-9.6` (plus `Complementary` / `Photon`) in `[VV Active]` mode and inspect `metalrtx_session_log.txt` for `[VV_BRIDGE_STATS]` (`o0`/`o1`), zero `MRTX_SeedLive_C*`, `vvCamLive=1` / `projFallback` / `mvFallback`, `[VV_BUF_PROBE]` (first 128 floats of `P06_VertexBuf0/1` & `P43_FragBuf0`), and clean `Time Override` UI.
