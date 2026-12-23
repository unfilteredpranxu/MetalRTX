# Agent Log 016 — MetalRTX v0.5.0: 8-Target MRT Pool, Synth G-Buffer, Live Lighting/Weather & 2D/3D LUT Loader

- **Date:** 2026-12-23
- **Model / Agent:** Antigravity (exact backend model ID not exposed in session metadata)
- **Branch / Base Commit:** `main` (base `5bd4555`, local commit follows — **not pushed**)
- **Task:** Prompt 016 — Upgrade `runtime/Sources/MetalRTX/` to **`MetalRTX v0.5.0`** (lazy 8-target `colortex0..7` MRT ping-pong pool, synthetic G-buffer pre-pass `mrtx_synth_gbuffer_frag`, final NaN/Inf guard clamp, live lighting/weather/camera matrix uniforms + Environment overrides, native 2D/3D LUT loader, and `v0.5.0` UI telemetry).

## Prompt Summary

1. **Task 1 — Real 8-Target MRT Ping-Pong Pool & Synthetic G-Buffer Pre-Pass:**
   - Parse `output_targets` (default `["colortex0"]` for `v0.4` compat) and `device_target` metadata in `MRTXPackManager`.
   - Allocate ONLY referenced `colortex0..colortex7` ping-pong slots (`RGBA16Float`, `MTLStorageModePrivate`, `RenderTarget | ShaderRead`), resize cleanly on resolution changes, release on pack switch / Built-in switch.
   - Add `mrtx_synth_gbuffer_frag` writing `colortex0` (sanitized color), `colortex1` (`gdepth`: linear depth + emissive + water + sky mask), and `colortex2` (`gnormal`: NaN-free unit-length view-space normal `* 0.5 + 0.5`).
   - Add final NaN/Inf guard clamp in `mrtx_copy_fs` / `mrtx_composite_fs` and route pack final output through it.
   - Preserve per-pass compile/PSO isolation (`failedShaderFiles` + `skippedPassCount`).
2. **Task 2 — Accurate Live Lighting, Weather & Camera Matrix Uniforms:**
   - Keep `[[buffer(0)]]` `MRTXFrameUniforms` (`368 B`) ABI unchanged and bind extended `[[buffer(1)]]` `MRTXExtendedUniforms` (`592 B`) carrying valid invertible `gbufferProjection`, `gbufferProjectionInverse`, `gbufferModelView`, `gbufferModelViewInverse`, `gbufferPreviousProjection`, `gbufferPreviousModelView`, `cameraPosition`, `previousCameraPosition`, `worldTime`, `sunAngle`, `sunPosition`, `moonPosition`, `shadowLightPosition`, `upPosition`, `skyColor`, `fogColor`, `eyeBrightness`/`eyeBrightnessSmooth`, `rainStrength`, smoothly damped `wetness`, `thunderStrength`, `isEyeInWater`, `nightVision`, `blindness`, `frameTimeCounter`, `frameTime`, and `frameCounter`.
   - Add Weather (`Auto / Clear / Rain / Storm`) and Time (`Auto / Noon / Sunset / Night`) override controls inside the menu.
3. **Task 3 — Native 2D & 3D LUT Texture Loader:**
   - Parse `luts` from `manifest.json` (both legacy strings and `v0.4.0` structured objects).
   - Load `.png` LUTs via `CGImage` → `MTLTextureType2D` (`RGBA8Unorm`) and raw `.dat` LUTs (`R8`, `RGB16F`→`RGBA16Float`, `RGBA16F`, `RGBA8`) → `MTLTextureType2D` or `MTLTextureType3D` with path-traversal checks and guaranteed `1×1` 2D / `1×1×1` 3D fallbacks.
4. **Task 4 — `MetalRTX v0.5.0` UI, Static Audit & Handoff:**
   - Bump exact version literal to `"MetalRTX v0.5.0"` / `"v0.5.0"`, keep non-collapsing `scrollHeightConstraint` (`[120.0, 310.0]`) and tight `Performance` tab, display live telemetry (`Active · <Profile> · <P> passes · <M> MRT · <L> LUTs`).
   - Run full runtime static audit + `studio/tests` (`14/14` OK), update `PROGRESS.md`, commit locally (do NOT push).

## Key Implementation Details

- **`MRTXExtendedUniforms` size correction caught by host `clang++`:** Initial `static_assert` used `576` bytes; clang++ accurately reported `592` bytes (`6*64 + 8*16 + 2*8 + 16*4 = 592`, 16-byte aligned). Updated `static_assert` and comments to `592`.
- **`MetalRTX_Cinema v2.1.0` compatibility preserved:** `native_metal` packs continue receiving `mrtx_gbuf_normal_water_fs` (`colortex1` normal+water mask), while `java_converted` packs reading `colortex1`/`colortex2`/`colortex3`/`gdepth`/`gnormal`/`composite` run `mrtx_synth_gbuffer_frag` (`colortex0..2`).
- **ARC safety hardening:** Changed `activeColortex` parameter on `resolvePackInputTexture` to `id<MTLTexture> __strong const *` and used explicit `uint32_t` cast for `kCGImageAlphaPremultipliedLast | kCGImageByteOrder32Big`.
- **Non-contiguous MRT slot accuracy:** `parseMRTColorSlotsFromSource()` parses `[[color(N)]]` indices directly from `struct MRTXFragOut` in the `.metal` source (capped `0..7`) before building `MTLRenderPipelineDescriptor`.
- **Zero raw blit copies:** Final `.mclpack` presentation always runs through `mrtx_copy_fs` (`safeFinalRGB` NaN/Inf clamp) onto `CAMetalDrawable`.

## Files Modified

- `runtime/Sources/MetalRTX/MetalRTXShaders.h` (`MRTXExtendedUniforms` `592 B`, `safeFinalRGB`, `mrtx_synth_gbuffer_frag`, final NaN/Inf clamp in `mrtx_copy_fs` & `mrtx_composite_fs`)
- `runtime/Sources/MetalRTX/MRTXPackManager.h` (`MRTXLUTInfo`, `device_target`/`runtime_target`/`luts`, `outputTargets`/`mrtColorSlots`/`isMRT`, lazy 8-target ping-pong pool fields, `resolveLUTForCompiledPack:`)
- `runtime/Sources/MetalRTX/MRTXPackManager.mm` (manifest `luts`/`output_targets`/`device_target` parsing, `parseMRTColorSlotsFromSource`, PNG/DAT 2D/3D LUT loader + 1×1/1×1×1 fallbacks, lazy `colortex0..7` pool allocation & release on switch, telemetry status string, version `v0.5.0`)
- `runtime/Sources/MetalRTX/MetalRTXMenu.h` (`weatherOverride`, `timeOverride` in `MetalRTXSettingsSnapshot`, version `v0.5.0`)
- `runtime/Sources/MetalRTX/MetalRTXMenu.mm` (`"MetalRTX v0.5.0"` / `"v0.5.0"`, `Weather Override` & `Time Override` segmented controls persisted in `NSUserDefaults`, live telemetry display in status footer, reset defaults updated)
- `runtime/Sources/MetalRTX/MetalRTX.mm` (`synthGBufferPSO`, `encodeSynthGBuffer`, `LiveEnvTracker`, `populateFrameAndExtendedUniforms`, 8-target MRT ping-pong execution, `[[buffer(1)]]` binding, LUT texture binding, final NaN-clamped presentation, `[MetalRTX v0.5.0]` banner)
- `PROGRESS.md`
- `docs/agent_logs/2026-12-23_016_metalrtx_v05_ultimate_engine.md` (this file)

## Verification Results

- Runtime `v0.5.0` static audit (exact `"MetalRTX v0.5.0"` literal, `[MetalRTX v0.5.0]`, `mrtx_synth_gbuffer_frag`, `safeFinalRGB`, forbidden tokens, balanced C++/ObjC++/MSL delimiters, valid embedded JSON, 0 file-scope `std::` globals, 32 unique `mrx_` hooks, host `clang++ -std=c++17 -Wall -Wextra -fsyntax-only` on `MetalRTXShaders.h` with `static_assert`s `48 / 368 / 592 B`): **PASSED (0 errors)**
- `python3 -m unittest discover -s studio/tests -v`: **`Ran 14 tests in 14.786s — OK`**

## Blockers & Notes

- Pond OS lacks `xcrun` / `iPhoneOS.sdk`, so full `arm64-apple-ios` compilation of `MetalRTX.dylib` (`v0.5.0`) and `verify-studio-metal` (`xcrun -sdk iphoneos metal -std=ios-metal2.4 -Werror -c`) execute on GitHub Actions (`macos-15-intel`) once pushed.
- Local branch `main` is ahead of `origin/main` (`1d2669e`); do NOT push until reviewed.
- `build/` and downloaded shader packs remain excluded from git.

## Exact Next Step

1. Review local commits and run `git push origin main` to trigger `.github/workflows/build-runtime.yml` (`build-runtime` for **`MetalRTX v0.5.0`** `.dylib` + `verify-studio-metal` 5-family `v0.5` MRT & `v0.4` compat Apple Metal `-Werror` gate).
2. Download `MetalRTX.dylib`, inject locally:
   `~/mc_re/venv/bin/python scripts/inject_dylib.py --ipa <input.ipa> --dylib <MetalRTX.dylib> --version v0.5.0`
3. Transfer `build/MetalRTX-v0.5.0.ipa` + `v0.5`-converted `.mclpack.zip` packs (`photon-src`, `SEUS Renewed`, `MakeUp - Ultra Fast`, etc.) via **LocalSend → LiveContainer** and test MRT rendering, live Weather/Time overrides, and `MetalRTX_Cinema v2.1.0` on iPad A16.
