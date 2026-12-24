# Agent Log 025 — MetalRTX v0.7.1: VV `P71`→`P72` Hook & `VV Debug View`

- **Date:** 2026-12-24
- **Model:** Antigravity (exact model string not exposed in runtime prompt)
- **Branch:** `main` (base commit `17f6975`)
- **Result:** Complete & locally committed (not pushed; Pond OS lacks `swift`/`xtool`/`xcrun` for ARM64 iOS `.dylib` compilation)

## Prompt Summary

Implement **`MetalRTX v0.7.1`** without touching `studio/`, `.mclpack` converters, or `[Standard]` mode's working path, and keeping shader uniform struct ABIs unchanged (`PP=48 Frame=368 Ext=592 Synth=64`):
1. Fix `[VV Active]` pass-graph execution trigger in `MetalRTX.mm` so `MRTX_VVGBufferBridge` → `MRTX_Pack_*` → `MRTX_PackToPostOut` / `MRTX_UpscaleCopy` (or `MRTX_PackFinalPresent`) execute right after VV's single-draw world-to-drawable blit (`P71`) and before UI (`P72`), emitting `[PASS_GRAPH]`, `[UNIFORMS_FULL]`, `[PROBE]`, `[POST_COPY]`, and `MRTX_*` entries in `metal_frame_dump.json`.
2. Add 6-option **`VV Debug View`** X-ray mode (`Off`, `Albedo`, `Normals`, `Depth`, `Shadow0`, `Lit/Alb`) in the Performance tab (`MetalRTXMenu.{h,mm}`, `MetalRTXShaders.h`, `MetalRTX.mm`).
3. Verify static audit + `clang++` ABI check, update `PROGRESS.md`, write this log, and commit locally on `main` (no push).

## Root Cause (`v0.7.0` iPad A16 Device Test)

- In `[VV Active]` mode (`74` passes, `2,012` draws), Bedrock renders the 3D world offscreen (`P06–P08` G-buffer `1557×1082`, `P18–P38` shadow cascades `2048×2048`, `P39–P70` lighting/water/volumetrics/tonemap in `RG11B10Float`) and only performs a **single-draw fullscreen blit** to the `2360×1640 BGRA8Unorm` drawable at `P71`, followed by UI at `P72` (`27` draws).
- `MetalRTX v0.7.0` only waited for Standard mode's multi-draw `BGRA8Unorm` world pass (`isWorldStart` / `isWorldEnd`), so zero `MRTX_*` or `MetalFX_*` passes ran while VV was active.

## Files Changed

- `runtime/Sources/MetalRTX/MetalRTXMenu.h` — added `int vvDebugView;` (`0=Off, 1=Albedo, 2=Normals, 3=Depth, 4=Shadow0, 5=Lit/Alb`) to `MetalRTXSettingsSnapshot`; bumped comment to `v0.7.1`.
- `runtime/Sources/MetalRTX/MetalRTXMenu.mm` — bumped banner/badge to `v0.7.1`; added `kKeyVVDebugView` persistence (default `0`, clamped `[0..5]`), 6-option `UISegmentedControl` (`VV Debug View`) below `VV Shadow Bridge` in Performance tab (`apportionsSegmentWidthsByContent = YES`, `9.5pt` font), `onVVDebugViewChanged:`, and Reset support.
- `runtime/Sources/MetalRTX/MRTXPackManager.h` & `runtime/Sources/MetalRTX/MRTXPackManager.mm` — bumped header/fallback session banner to `v0.7.1`.
- `runtime/Sources/MetalRTX/MetalRTXShaders.h` — bumped comments to `v0.7.1`; added `mrtx_vv_debug_view_frag` reusing `PostProcessUniforms` (`48 B`, mode passed in `u.exposure`: `1=Albedo` raw `C1`, `2=Normals` `n*0.5+0.5`, `3=Depth` linearized `VV_PostWaterDepth` log-grayscale with sky=0, `4=Shadow0` `depth2d<float>` grayscale, `5=Lit/Alb` `clamp(lit / max(albedo, 0.001), 0.0, 2.0) * 0.5`).
- `runtime/Sources/MetalRTX/MetalRTX.mm` —
  - Bumped banner/comment/`NSLog` to `v0.7.1`.
  - Added `vvDebugViewPSO`, `vvOpaqueDepthRaw`, and `vvLitHDRCopyTex` on `MRTXRenderResources` (ARC-safe names, zero banned prefixes), updated `ActiveWorldFrame::settings` initializer (16 fields), added `vvPostProcessedThisFrame` / `litHDRCapturedThisFrame` / `litHDRCmdBuf` / `litHDRRaw` on `VVLiveState`, and added lazy heap singletons (`vvLitHDREncoderPtr`, `vvP71Armed`, `vvP71Mutex`, `vvP71EncMap`).
  - Added `vvP71RegisterEncoder`, `vvP71RecordDraw` (in all 6 `mrx_draw*` hooks), and `vvMaybeRunOnP71End` (called right after `orig(self, _cmd)` and `vvProbeOnEndEncoding(self)` in `mrx_endEncoding`): fires once per frame only when `entry.drawCount == 1` on a single-color drawable target after VV G-buffer + shadow passes ran. Zero overhead in `[Standard]` mode.
  - Added `vvMaybeCaptureLitHDROnEnd` snapshotting the first `gbufW×gbufH` `RG11B10Float` pass after `seenShadowThisFrame` into `vvLitHDRCopyTex` (`RGBA16Float`, `Private`) **only** when `vvDebugView == 5`.
  - Added `encodeVVDebugView` (bypasses active pack passes, binds `vvGbufC1`, `vvGbufC2`, `vvPostWaterDepthTex`/`vvOpaqueDepthTex`/`depthWhiteTex`, `vvShadowSlice0View`/`worldDepth`, `vvLitHDRCopyTex`/`vvGbufC1`, arms `passGraphArmed()` on `Dump Frame`).
  - Added `recordInternalPassForFrameDump` called from `recordPassGraphDescriptor` when `isInternal && isCapturingFrame()` so `MRTX_*` passes appear in `metal_frame_dump.json` in exact execution order.
  - Updated `executePackOnCommandBuffer` to use VV depth (`probeDepthTex` + `vvOpaqueDepthTex`) for `[DEPTH_PROBE]`/`[PROBE]` when `useVVBridge` is active, and to seed `res.worldColor` from `res.vvGbufC1` for `Built-in` and native packs (e.g. `MetalRTX_Cinema`) only when `frame.vvActive == true` (skipping stale `encodeOpaqueDepthSnapshot` in VV mode).
  - Reset all VV per-frame state and `vvP71EncMap` / `vvLitHDREncoderPtr` on `onFrameBoundaryPresent()`; clear `vvLitHDRCopyTex` whenever `!wasVV` or `vvDebugView != 5`.
- `PROGRESS.md` — updated active phase, last updated, added Prompt 026 checklist while preserving existing Prompt 025 pack-reconversion entry, and updated Exact Next Step.

## Verification Output

1. **Runtime static audit + `clang++ -std=c++17 -Wall -Wextra -Werror` ABI check:**
   - `ABI OK: PP=48 Frame=368 Ext=592 Synth=64`
   - `MetalRTXSettingsSnapshot fields=16 init_items=16`
   - `draw_hooks=6 vvP71RecordDraw_calls=6`
   - `bad_globals=0` across all 6 files in `runtime/Sources/MetalRTX/`
   - Balanced `{}` / `()` / `[]` across all 6 files and embedded `R"MSL(...)MSL"` block
   - Zero ARC-banned `@property` names, zero bare `typeof(`, zero `UIVisualEffectView` / `UIBlurEffect` / `UIMenu` / `UIAlertController` / `contentEdgeInsets` / `@R"`
   - Only `copyFromTexture:` in code is `[blit copyFromTexture:tex ... toBuffer:buf ...]` (line 1499, read-only `[VV_GBUF_PROBE]` staging buffer — zero drawable blits)
   - `ZERO stale v0.7.0 in runtime/Sources/MetalRTX/`
   - `git diff --name-only -- studio` returned empty (`studio/` strictly untouched)
   - Note: initial regex audit flagged comments (`CydiaSubstrate`), line 1499 buffer blit, lazy singleton *functions* starting with `std::`, and `MRTXFrameUniforms`/`MRTXExtendedUniforms` living outside the raw MSL literal; secondary targeted checks confirmed 0 real violations.
2. **Diff stat (runtime files):**
   - `runtime/Sources/MetalRTX/MRTXPackManager.h`: `+1/-1`
   - `runtime/Sources/MetalRTX/MRTXPackManager.mm`: `+2/-2`
   - `runtime/Sources/MetalRTX/MetalRTX.mm`: `+403/-25`
   - `runtime/Sources/MetalRTX/MetalRTXMenu.h`: `+2/-1`
   - `runtime/Sources/MetalRTX/MetalRTXMenu.mm`: `+54/-7`
   - `runtime/Sources/MetalRTX/MetalRTXShaders.h`: `+64/-4`

## Blockers

- **Pond OS local toolchain:** `swift`, `xtool`, and `xcrun`/`iPhoneOS.sdk` are not installed on Pond OS, so full `arm64-apple-ios` compilation of `MetalRTX.dylib` `v0.7.1` and real Apple Metal compilation of `mrtx_vv_debug_view_frag` must run in GitHub Actions (`.github/workflows/build-runtime.yml`, `macos-15-intel`).
- **Not pushed:** Per prompt instructions, commit stays local on `main` until user pushes.
- **Note on untracked file:** `docs/agent_logs/2026-12-24_025_muse-ember-1.1-free_reconvert_5packs_studio_v053.md` was already present as an untracked file from the earlier Prompt 025 reconversion task and was left untouched.

## Exact Next Step

1. Push `main` (when ready) so `.github/workflows/build-runtime.yml` compiles `MetalRTX.dylib` **`v0.7.1`** on `macos-15-intel`.
2. Inject `build/MetalRTX-v0.7.1.ipa` and transfer via LocalSend → LiveContainer alongside the 5 `Studio v0.5.3` `.mclpack.zip` bundles in `build/converted/`.
3. Verify on iPad A16 in `[VV Active]` mode: (a) `VV Debug View` (`Albedo`/`Normals`/`Depth`/`Shadow0`/`Lit/Alb`), (b) `Pack Exposure = 0.01` visibly affects output, (c) `[PASS_GRAPH]`, `[UNIFORMS_FULL]`, `[PROBE]`, `[POST_COPY]` emitted in `metalrtx_session_log.txt`, and (d) `MRTX_*` passes appear between `P71` and `P72` in `metal_frame_dump.json` — then proceed to Phase 2 (locking VV depth/projection/lightmap onto `MakeUp-UltraFast`).
