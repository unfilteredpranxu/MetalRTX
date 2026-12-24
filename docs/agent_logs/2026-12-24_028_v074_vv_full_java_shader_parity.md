# Agent Log 028 — MetalRTX v0.7.4: Phase 2B Full VV Java Shader Parity

- **Date:** 2026-12-24
- **Model:** Antigravity (exact model string not exposed in runtime prompt)
- **Branch:** `main` (base commit `3a9128a`)
- **Result:** Complete & locally committed (not pushed; Pond OS lacks `swift`/`xtool`/`xcrun` for ARM64 iOS `.dylib` compilation)

## Prompt Summary

Ship **`MetalRTX v0.7.4` (Phase 2B — Full Vibrant Visuals Java Shader Parity & Multi-Pack Graphical Overhaul)** without touching `studio/` or breaking `[Standard]` mode, preserving `PP=48 Frame=368 Ext=592 Synth=64`:
1. Fix `P06` G-buffer capture (never latch onto `P05` `Clear`, 0 draws) + inspect vertex buffer/offset/bytes + strict `Projection`/`ModelView` validation + `[VV_BUF_PROBE]` dump.
2. Stabilize `vvCamLive=1` across cubemap-shift frames (ignore `256/128/64/32/16` square passes, carry forward with `vvCamStaleFrames` up to 30 frames).
3. Fix ~10× dark pre-exposure `vvLitHDR` (`0.022–0.041`) via flicker-free adaptive exposure normalization (`mrtx_vv_exposure_cs`) and openness-based `o1(lm)` (`skyLight` `0.6–1.0` outdoors even at night, warm-excess/emissive `blockLight`).
4. Honor `colortexN.clear = false` + automatic temporal/history feedback preservation (`persistentPingFlipMask`, clear once on load/resize/dimension change).
5. Extract live shadow cascade 0 matrix from `P43_FragBuf0[72..127]` (`MRTXShadowUniforms` `256 B` at `[[buffer(2)]]`, keeping `MRTXExtendedUniforms` `592 B` untouched) with synthetic ortho fallback.
6. Audit 5-pack Iris contract parity (camera-rotated light vectors, previous-frame temporal matrices, `depthtex0`/`depthtex1/2`, live `eyeBrightness`/`eyeBrightnessSmooth`, smooth continuous `mrtx_copy_fs` shoulder).
7. Bump version to `v0.7.4`, run ABI + 7-part host C++17 unit test + static audit, update `PROGRESS.md`, write this log, and commit locally on `main` (no push).

## Root Causes Fixed

1. **`P06_VertexBuf0: not captured`:** `vvP06EncoderPtr()` latched onto `P05` (`MTLLoadActionClear`, 0 draws). Now only latches onto `MTLLoadActionLoad` full-res passes (`P06+`) until both `Projection` and `ModelView` match, and inspects `setVertexBuffer`, `setVertexBuffers:offsets:withRange:`, `setVertexBufferOffset:atIndex:` (via per-frame `p06VertexBufs[4]`), and `setVertexBytes:length:atIndex:`.
2. **Pre-exposure `vvLitHDR` ~10× dark (`terr=0.041, alb=0.39`):** Added 1-thread `mrtx_vv_exposure_cs` compute pass (zero stall, reads previous frame's shared 32-byte buffer) + EMA `computeVVAdaptiveExposureAndEye()` (`[1.0, 14.0]`, day/sunset/night targets, highlight guard `8.0 / maxLit`), feeding `expGain` via `mvRows[0].w`. Decoupled outdoor `skyLight` from raw dark radiance (`upBias` hemisphere openness + exposure-normalized `lit/alb` ratio).
3. **Temporal/history buffer wiping (`MakeUp` Bayer dithering, `SEUS-Renewed` exposure collapse):** Real source scan found `clear = false` in `MakeUp-UltraFast` (`colortex0..3, gaux1..4`), `SEUS-Renewed` (`gaux4`), `Complementary` (`colortex1,2,4,5,7,14`), and `photon` (`colortex1,2,4..12,14,15`), while `Studio v0.5.3` `manifest.json` didn't emit clear keys. `MRTXPackManager.mm` now parses manifest clear keys + `shaders.properties`/GLSL `clear=false` directives + auto-detects non-contract read-before-write & written feedback buffers (`MakeUp C3/C5`, `SEUS-Renewed C4/C7`, `Complementary C5`, `Photon C4/C6/C11/C12/C14`). `MetalRTX.mm` clears them once (`MRTX_ClearOnce_C*`) on load/resize/dimension change and preserves both GPU textures and `persistentPingFlipMask` across frames.
4. **Cubemap-shift `vvCamLive` drops:** Explicitly rejects square `256/128/64/32/16` passes across G-buffer, lighting, `litHDRRaw`, and uniform inspection; carries forward `camPos`/`proj`/`view`/`shadowMat` inside `LiveEnvTracker` for up to 30 stale frames (`vvCamStaleFrames`), resetting only when `!wasVV`.
5. **Shadow cascade 0 & `mrtx_copy_fs` shoulder:** Added `MRTXShadowUniforms` (`256 B` at `[[buffer(2)]]`), `tryExtractVVShadowCascade0()` scanning `P43_FragBuf0[72..127]` with synthetic ortho fallback (`makeOrthoShadowMatrices`), and replaced the discontinuous `peak > 1.0` jump in `mrtx_copy_fs` / `mrtxPostCopyChannel` with a continuous `smoothstep(0.85, 2.0, peak)` ACES blend (and `smoothstep(20.0, 64.0, peak)` extreme-HDR log blend). Also caught & fixed `peak` → `p` inside `mrtxPostCopyChannel` before running tests.

## Files Changed (`+775/-108` across 6 runtime files; `studio/` untouched)

- `runtime/Sources/MetalRTX/MetalRTXShaders.h` (`+101/-33`): added `MRTXShadowUniforms` (`256 B`), continuous `mrtx_copy_fs` shoulder, `expGain` (`mvRows[0].w`) + openness `o1(lm)` in `mrtx_vv_gbuffer_bridge_frag`, and `mrtx_vv_exposure_cs`; bumped comments to `v0.7.4`.
- `runtime/Sources/MetalRTX/MRTXPackManager.h` (`+5/-1`) & `MRTXPackManager.mm` (`+104/-4`): added `persistentColortexMask`, `persistentClearedMask`, `persistentPingFlipMask`, `lastDimensionId`, explicit + GLSL/properties + automatic feedback `clear=false` parsing, reset on pool rebuild, and `persistent (clear=false)=0x... [...]` logging; bumped to `v0.7.4`.
- `runtime/Sources/MetalRTX/MetalRTX.mm` (`+561/-66`): `vvExpPSO`/`vvExpReadbackBuf`, `isVVCubemapSize`, `computeVVAdaptiveExposureAndEye`, `encodeVVExposureSample`, `makeOrthoShadowMatrices`, `tryExtractVVShadowCascade0`, upgraded `tryExtractVVPerspectiveProj` & `tryExtractVVOrthonormalRot3x3`, `inspectVVUniformBytes`, vertex buffer/offset/bytes hooks, `P05` Clear reject / `P06+` Load latch, cubemap carry-forward (`vvCamStaleFrames`), `MRTX_ClearOnce_C*` + `persistentPingFlipMask` persistence, `[[buffer(2)]]` shadow binding, live `eyeBrightness`/`eyeBrightnessSmooth`, smooth `mrtxPostCopyChannel`, updated `[UNIFORMS_FULL]` & `[VV_BRIDGE_STATS]`; bumped to `v0.7.4`.
- `runtime/Sources/MetalRTX/MetalRTXMenu.h` (`+1/-1`) & `MetalRTXMenu.mm` (`+3/-3`): bumped version strings to `v0.7.4`.
- `PROGRESS.md`: updated active phase, last updated, Prompt 028 device-test note, added Prompt 029 checklist, updated Exact Next Step.

## Verification Output

1. **ABI check (`clang++ -std=c++17 -Wall -Wextra -Werror`):**
   - `ABI OK: PP=48 Frame=368 Ext=592 Synth=64 Shadow=256`
2. **7-part host C++17 unit test (verbatim functions extracted from `MetalRTX.mm`):**
   - `[1/7] P05 Clear reject / P06 Load accept: PASS`
   - `[2/7] Projection (StdZ/RevZ/RowGL/Aspect/FOV/Inv): PASS`
   - `[3/7] ModelView + cubemap reject + sun/up transform: PASS`
   - `[4/7] Cubemap-shift carry-forward (30 frames + recover): PASS`
   - `[5/7] Adaptive exposure (day=8.09x night=4.39x bright=1.00x) + LM (day/night/torch/cave): PASS`
   - `[6/7] Persistent clear=false feedback mask (MakeUp C3/C5): PASS`
   - `[7/7] Shadow cascade 0 ortho decomposition + synthetic fallback: PASS`
   - **`ALL 7/7 UNIT TESTS PASSED`**
   *(Initial harness run failed solely on `-Wunused-function normalize3`; fixed by adding `makeOrthoShadowMatrices` test coverage in `[7/7]`.)*
3. **Static audit:**
   - `MetalRTXSettingsSnapshot fields=16 init_items=16`
   - `depthtex0` verified binding `vvPostWaterDepthTex` (no `vvPostWaterDepthRaw`); `depthtex1`/`depthtex2` verified binding `vvOpaqueDepthTex`
   - `STATIC AUDIT: PASSED (0 errors across 6 runtime files)` (zero stale `v0.7.3`/`v0.7.2`/`v0.7.1`/`v0.7.0`, balanced delimiters including embedded MSL, `bad_globals=0`, zero ARC-banned properties, zero bare `typeof(`, zero forbidden tokens, `studio/` diff empty)

## Blockers

- **Pond OS local toolchain:** `swift`, `xtool`, and `xcrun`/`iPhoneOS.sdk` are not installed on Pond OS, so full `arm64-apple-ios` `.dylib` compilation and Apple Metal compilation of `mrtx_vv_exposure_cs` / updated `mrtx_vv_gbuffer_bridge_frag` / `mrtx_copy_fs` must run in GitHub Actions (`.github/workflows/build-runtime.yml`, `macos-15-intel`).
- **Pre-existing converted `.metal` files:** `build/converted/` bundles generated by `Studio v0.5.3` only declare `[[buffer(0)]]` and `[[buffer(1)]]` (not yet `[[buffer(2)]]`); binding `MRTXShadowUniforms` at `[[buffer(2)]]` is safe/zero-cost on Metal today and ready for a future `Studio` release without altering `MRTXExtendedUniforms` (`592 B`).
- **Not pushed:** Commit stays local on `main` per instructions. Pre-existing untracked `docs/agent_logs/2026-12-24_025_muse-ember-1.1-free_reconvert_5packs_studio_v053.md` was left untouched.

## Exact Next Step

1. Push `main` (when ready) so CI builds `MetalRTX.dylib` **`v0.7.4`** on `macos-15-intel`.
2. Inject `build/MetalRTX-v0.7.4.ipa` via `scripts/inject_dylib.py` and transfer via LocalSend → LiveContainer alongside the 5 `.mclpack.zip` bundles in `build/converted/`.
3. Verify all 5 Java packs (`MakeUp-UltraFast-9.6`, `ComplementaryReimagined r5.10.1`, `SEUS-Renewed-v1.0.1`, `SEUS-v11.0`, `photon`) in `[VV Active]` mode and inspect `metalrtx_session_log.txt` for `P06_VertexBuf0` + `projFallback=0`/`mvFallback=0`/`vvShadowMatLive=0/1`, `vvCamLive=1` + low `vvCamStale`, `vvExpGain` + outdoor `o1(lm)` (`0.6–1.0`), and `persistent (clear=false)` history buffers.
