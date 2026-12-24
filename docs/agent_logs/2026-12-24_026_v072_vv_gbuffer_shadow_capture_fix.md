# Agent Log 026 — MetalRTX v0.7.2: VV G-Buffer Lock, `Shadow0` `R32Float` Fix, `depthtex0` & `P78` `vvLitHDR`

- **Date:** 2026-12-24
- **Model:** Antigravity (exact model string not exposed in runtime prompt)
- **Branch:** `main` (base commit `c515081`)
- **Result:** Complete & locally committed (not pushed; Pond OS lacks `swift`/`xtool`/`xcrun` for ARM64 iOS `.dylib` compilation)

## Prompt Summary

Fix the 3 exact `[VV Active]` capture bugs proven by `v0.7.1` X-ray debug views and `metal_frame_dump.json`, strictly keeping `studio/` and `[Standard]` mode untouched and preserving `PP=48 Frame=368 Ext=592 Synth=64`:
1. Lock `VV_Gbuf_C0/C1/C2` strictly to full-res (`>= 1024`, 2D, exact G-buffer `width×height`, exact pixel format) so later passes like `P60` (`32×32 RGBA8Unorm`, `390×271 2DArray`) can never overwrite `C1`/`C2`, and capture `vvLitHDR` from the final full-res `RG11B10Float` pass (`P78`, right before `P79` `BGRA8Unorm` blit).
2. Fix `Shadow0` cascade-0 capture from `P47` (`fragTex[8]`, `2048×2048 Depth32Float 2DArray`), copy slice 0 to `R32Float` (`MRTX_VVShadowCascade0_R32F`), stretch `Shadow0` debug view with `clamp((d - 0.5) * 2.5, 0.0, 1.0)`, fix `VV Shadow Bridge` propagation (`vvShadows=1` + `shadowtex0/1` binding), and bind `MRTX_VVPostWaterDepth_R32F` (`P21`) to `depthtex0`.
3. Bump runtime version to `v0.7.2`, run static audit + `clang++` ABI check, update `PROGRESS.md`, write this log, and commit locally on `main` (no push).

## Exact Root Causes Found in `MetalRTX.mm` (`v0.7.1`)

1. **`C1`/`C2` overwrite:** `vvP38EncoderPtr()` matched single-output `RG11B10Float` passes like `P60`, and `mrx_setFragmentTexture` accepted any `RGBA8Unorm` / `RGBA16Float` texture without checking `MTLTextureType2D` or matching `gbufW×gbufH` — overwriting `C1` with `32×32` and `C2` with `390×271 2DArray`.
2. **`Shadow0` solid white & `vvShadows=0`:** `P47` outputs **2** `RG11B10Float` color targets, so `!descriptor.colorAttachments[1].texture` skipped `P47` completely. Consequently `vvShadowSlice0View` stayed `nil`, `useVVShadowNow` evaluated to `NO` (`vvShadows=0`) even though `MetalRTXMenu.mm` already propagated `vvShadowBridgeEnabled` cleanly, and `Shadow0` fell back to empty `worldDepth` (`1.0` white).
3. **`depthtex0` & `vvLitHDR`:** `resolvePackInputTexture` returned raw `D32F_S8` (`vvPostWaterDepthRaw`) instead of `MRTX_VVPostWaterDepth_R32F` (`vvPostWaterDepthTex`), and `vvLitHDREncoderPtr()` captured the *first* `gbufW×gbufH` `RG11B10Float` pass after shadows instead of the *final* pass (`P78`).

## Files Changed

- `runtime/Sources/MetalRTX/MetalRTX.mm` —
  - Bumped header comment, session banner, and `NSLog` to `v0.7.2`.
  - Added `isExactVVGbuf2D()` enforcing `MTLTextureType2D`, exact `gbufW×gbufH` (`>=1024×512`), and exact pixel format in `P06–P11` capture, `vvInspectFragmentTexture()`, and `vvMaybeRunOnP71End()` sync.
  - Added `vvLightingActive()` fast atomic gate (cleared on `onFrameBoundaryPresent()`) and `vvInspectFragmentTexture()` called from both `mrx_setFragmentTexture` and `mrx_setFragmentTexturesRange` to capture the **first** `2048×2048 Depth32Float 2DArray` shadow cascade after shadow passes (`P47 fragTex[8]`).
  - Added `ensureVVShadowSlice0View()` (with one-time diagnostic log if `ShaderRead` is missing or `newTextureViewWithPixelFormat:` returns `nil`) and `ensureVVShadowR32Copy()` (copies slice 0 → `MRTX_VVShadowCascade0_R32F` once per frame whenever `vvShadowBridgeEnabled || vvDebugView == 4`).
  - Updated `P47` detection to accept `2` `RG11B10Float` outputs (`hasSecondRG11`, or first single-output fallback) and updated `vs.litHDRRaw` on every full-res `2D` `RG11B10Float` pass after shadows so `vvMaybeRunOnP71End()` copies the exact final `P78` output once when `vvDebugView == 5` (removed dead `vvLitHDREncoderPtr` and `vvMaybeCaptureLitHDROnEnd`).
  - Updated `executePackOnCommandBuffer()` to check `useVVShadowNow = (useVVBridge && frame.settings.vvShadowBridgeEnabled && res.vvShadowR32Tex != nil)` (single copy/frame, logs `vvShadows=1`).
  - Updated `resolvePackInputTexture()` so `depthtex0` in VV mode strictly binds `res.vvPostWaterDepthTex` (`MRTX_VVPostWaterDepth_R32F`), falling back to `res.vvOpaqueDepthTex` → `res.depthWhiteTex` (never raw `D32F_S8`).
  - Updated `encodeVVDebugView()` to bind `res.vvShadowR32Tex` (fallback `res.depthWhiteTex`) at `[[texture(3)]]`.
  - Cleared `vvShadowR32Tex` when `!wasVV` and reset `p47MatchedThisFrame`, `shadow0CapturedThisFrame`, `shadowArrayRaw`, and `vvLightingActive()` on `onFrameBoundaryPresent()`.
- `runtime/Sources/MetalRTX/MetalRTXShaders.h` — bumped comments to `v0.7.2`; switched `mrtx_vv_debug_view_frag` `vvShadow0` from `depth2d<float>` to `texture2d<float>` and applied `clamp((sd - 0.5) * 2.5, 0.0, 1.0)` contrast stretch in `mode == 4` (`Shadow0`).
- `runtime/Sources/MetalRTX/MetalRTXMenu.h`, `MetalRTXMenu.mm`, `MRTXPackManager.h`, `MRTXPackManager.mm` — bumped version banners/badges/comments to `v0.7.2`.
- `PROGRESS.md` — updated active phase, last updated, added Prompt 027 checklist, marked Prompt 026 iPad test complete with pointer to `v0.7.2`, updated Exact Next Step.

## Verification Output

- `ABI OK: PP=48 Frame=368 Ext=592 Synth=64` (`clang++ -std=c++17 -Wall -Wextra -Werror`)
- `MetalRTXSettingsSnapshot fields=16 init_items=16`
- `copyFromTexture calls in code (1): ['[blit copyFromTexture:tex']` (staging-buffer probe only)
- `AUDIT PASSED: 0 errors across 6 runtime files` (balanced delimiters including embedded MSL, `bad_globals=0`, zero ARC-banned properties, zero bare `typeof(`, zero forbidden UI/jailbreak tokens, zero dead symbols `vvLitHDREncoderPtr`/`vvMaybeCaptureLitHDROnEnd`, `depthtex0` branch verified free of `vvPostWaterDepthRaw`, zero stale `v0.7.1`/`v0.7.0`, `studio/` diff empty)
- Diff stat (runtime files):
  - `runtime/Sources/MetalRTX/MRTXPackManager.h`: `+1/-1`
  - `runtime/Sources/MetalRTX/MRTXPackManager.mm`: `+2/-2`
  - `runtime/Sources/MetalRTX/MetalRTX.mm`: `+204/-120` (net `+219/-135` across all 6 runtime files)
  - `runtime/Sources/MetalRTX/MetalRTXMenu.h`: `+1/-1`
  - `runtime/Sources/MetalRTX/MetalRTXMenu.mm`: `+3/-3`
  - `runtime/Sources/MetalRTX/MetalRTXShaders.h`: `+8/-8`

## Blockers

- **Pond OS local toolchain:** `swift`, `xtool`, and `xcrun`/`iPhoneOS.sdk` are unavailable locally, so ARM64 iOS `.dylib` compilation and Apple Metal compilation of the updated `mrtx_vv_debug_view_frag` await GitHub Actions (`.github/workflows/build-runtime.yml`, `macos-15-intel`).
- **Not pushed:** Commit remains local on `main` per instructions.

## Exact Next Step

1. Push `main` (when ready) to build `MetalRTX.dylib` **`v0.7.2`** on `macos-15-intel`.
2. Inject `build/MetalRTX-v0.7.2.ipa` and transfer via LocalSend → LiveContainer alongside the 5 `Studio v0.5.3` `.mclpack.zip` packs in `build/converted/`.
3. Verify in `[VV Active]` mode: all 5 `VV Debug View` modes (`Albedo` `1557×1082`, `Normals`, `Depth`, stretched `Shadow0`, clean `Lit/Alb` `P78/C1`), `vvShadows=1` with `VV Shadow Bridge` ON, and `[BIND]` showing `depthtex0=MRTX_VVPostWaterDepth_R32F` — then move to Phase 2 (locking VV depth/projection/lightmap onto `MakeUp-UltraFast`).
