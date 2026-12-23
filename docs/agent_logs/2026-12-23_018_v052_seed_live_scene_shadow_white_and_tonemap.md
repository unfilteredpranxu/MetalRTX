# Agent Log 018 — MetalRTX v0.5.2: Live-Scene Buffer Seeding, Shadow-White Defaults, Lit Synth G-Buffer & Pack Exposure/Soft Tonemap

- **Date:** 2026-12-23
- **Model / Agent:** Antigravity (exact backend model ID not exposed in session metadata)
- **Branch / Base Commit:** `main` (base `8ecb12c`, local commit follows — **not pushed**)
- **Task:** Prompt 018 — Fix the pure-black (`ComplementaryReimagined`, `SEUS-Renewed`, `photon-src`) and blown-out-white (`SEUS-v11.0`) rendering bugs discovered in real iPad A16 testing of `MetalRTX v0.5.1` (where all 5 packs compiled with **0 errors**: `photon-src` 26/26 @ 57 FPS, `SEUS-Renewed` 8/8 @ 41 FPS, `ComplementaryReimagined` 5/5 @ 57 FPS, `SEUS-v11` 3/3 @ 53 FPS).

## Real-Device Root Causes Fixed (`MetalRTX v0.5.2`)

1. **Pre-read `colortex3..7` cleared to black `(0, 0, 0, 1)`:**
   - Packs with deferred upstream passes (e.g., `ComplementaryReimagined` where `final.metal` reads `colortex3`, or `SEUS-Renewed` reading `colortex4`/`colortex6`) sampled black textures cleared by `encodeClearColorTexture()`.
   - **Fix (`MRTXPackManager.h/.mm`, `MetalRTX.mm`):**
     - Added `seedColorMask` (`uint32_t`) on `MRTXCompiledPack`, computed in `compilePackAsync:` while walking `compiledPasses` in execution order (`writtenSoFarMask` tracks only actually-written targets, avoiding false positives when `outputTargets` overrides `mrtSlots`). Any `colortexN` read before an earlier pass writes it sets its bit in `seedColorMask` (logged as `seedMask=0x%02x` in `pack_compiled`).
     - Added `rgba16fCopyPSO` (`mrtx_copy_fs` compiled for `MTLPixelFormatRGBA16Float` — note: renamed from an initial `copyRGBA16F_PSO` caught by our ARC property-name audit!).
     - In `executePackOnCommandBuffer`, any referenced `colortex3..7` slot with its bit in `seedColorMask` is seeded with Bedrock's live `res.worldColor` via `rgba16fCopyPSO` (`MRTX_SeedLive_C%d`, `rawSeedU = {}`, `pingFlip[i] = true` to avoid read/write hazard) instead of black `(0,0,0,1)`. Only scratch targets written before read are cleared. Also seeds `colortex3..7` for non-`native_metal` packs even if `needsSynthGBuffer == NO`.

2. **Missing/dark shadow & depth fallbacks (`shadowtex*`, `shadowcolor*`, `depthtex1`/`depthtex2`):**
   - Requests for `shadowtex0`, `shadowtex1`, `shadow`, `watershadow`, `shadowcolor0`, and `shadowcolor1` fell through to `worldColor` (or `0.0`), zeroing out deferred lighting.
   - **Fix (`MetalRTX.mm`):**
     - Added lazily initialized `1x1` `MTLStorageModeShared` `shadowWhiteTex` (`RGBA16Float`, half-float `(1.0, 1.0, 1.0, 1.0)` = `0x3C00` × 4) and `1x1` `depthWhiteTex` (`R32Float`, `1.0f`) via `replaceRegion:` (zero blits).
     - Updated `resolvePackInputTexture` (case-insensitive) to return `res.shadowWhiteTex` for `shadowtex0`, `shadowtex1`, `shadow`, `watershadow`, `shadowtex0hw`, `shadowtex1hw`, `shadowcolor0`, `shadowcolor1`, and `watershadowcolor` (and for `noisetex` when no bundled LUT exists).
     - Guaranteed `depthtex1`, `depthtex2`, and `dhdepthtex*` bind `res.opaqueDepthTex` (`R32Float` `texture2d<float>`) with `res.depthWhiteTex` fallback — never binding `depth2d<float>` `res.worldDepth` into a `texture2d<float>` slot.

3. **Non-zero daylight/AO baseline in synthetic G-buffer (`MetalRTXShaders.h`):**
   - Updated `mrtx_synth_gbuffer_frag`:
     - `out.colortex0 = float4(cleanCol, 1.0);`
     - `out.colortex1 = float4(linearNorm, emissive, skyMask, 1.0);` (`.w = 1.0` daylight/AO baseline so Java deferred lighting never multiplies albedo by `0.0`).
     - `out.colortex2 = float4(safeN * 0.5 + 0.5, 1.0);` (unit-length view-space normal, NaN-guarded).
     - Silenced unused-local warnings with `(void)nOpaque; (void)zOpaque;`.

4. **Global Pack Exposure / Gain & Reinhard Soft Tonemap (`MetalRTXShaders.h`, `MetalRTX.mm`, `MetalRTXMenu.h/.mm`):**
   - Updated `mrtx_copy_fs` to accept `constant PostProcessUniforms &u [[buffer(0)]]`. When `u.fogIntensity > 0.5`, applies `c *= max(u.exposure, 0.01);` and (if `u.vignetteSharpen > 0.5`) `c = c / (1.0 + c);`, always NaN/Inf-guarded by `safeFinalRGB(c)`.
   - All raw copies (`MRTX_SeedLive_C*`, `MRTX_MissingFinalFallback`, `native_metal` `MetalRTX_Cinema v2.1.0`, and MetalFX intermediate copies) keep `fogIntensity == 0.0f` so they remain exact un-tonemapped copies.
   - For converted `.mclpack` packs (`!isNativePack`), applies `presentU` (`packExposureGain` `0.10..2.50` default `1.00`, `packSoftTonemap` default `YES`) on final presentation (`MRTX_PackFinalPresent`, or `MRTX_PackToPostOut` before `BGRA8Unorm` clamping when MetalFX Spatial is active, or `MRTX_UpscaleCopy` when `directToPostOut`).
   - Exposed compact **`Pack Exposure`** slider and **`Soft Tonemap`** switch inside the `Performance` tab (`spacing = 8.0`, `UIStackViewDistributionFill`, zero wasted gaps), persisted in `NSUserDefaults` (`com.metalrtx.packExposureGain`, `com.metalrtx.packSoftTonemap`) without wiping existing settings, and reset in `onResetDefaultsTapped:`.
   - Bumped version literals everywhere to **`"MetalRTX v0.5.2"`** / **`"v0.5.2"`** / **`[MetalRTX v0.5.2]`**.

## Files Modified

- `runtime/Sources/MetalRTX/MetalRTXShaders.h` (`mrtx_copy_fs` gain + optional Reinhard rolloff, `mrtx_synth_gbuffer_frag` `.w = 1.0` daylight/AO baseline, `v0.5.2` comments)
- `runtime/Sources/MetalRTX/MRTXPackManager.h` (`seedColorMask` property, `v0.5.2` comment)
- `runtime/Sources/MetalRTX/MRTXPackManager.mm` (`writtenSoFarMask` + `seedColorMask` computation & `seedMask=0x%02x` debug log, `v0.5.2` comment)
- `runtime/Sources/MetalRTX/MetalRTX.mm` (`rgba16fCopyPSO`, `shadowWhiteTex`, `depthWhiteTex`, `resolvePackInputTexture` shadow/depth fallbacks, `MRTX_SeedLive_C%d` live seeding, `presentU` on final presentation of non-native packs, `ActiveWorldFrame` initializer, `[MetalRTX v0.5.2]`)
- `runtime/Sources/MetalRTX/MetalRTXMenu.h` (`packExposureGain`, `packSoftTonemap` fields on `MetalRTXSettingsSnapshot`, `v0.5.2` comment)
- `runtime/Sources/MetalRTX/MetalRTXMenu.mm` (`"MetalRTX v0.5.2"` / `"v0.5.2"`, `NSUserDefaults` keys, `Pack Exposure` slider + `Soft Tonemap` switch in `Performance` tab, reset handling)
- `PROGRESS.md`, `docs/agent_logs/2026-12-23_018_v052_seed_live_scene_shadow_white_and_tonemap.md` (this file)

## Verification Results

- **Caught & fixed during audit:** First audit pass flagged `ARC-BANNED @property copyRGBA16F_PSO in MetalRTX.mm` (starts with `copy` + uppercase `R`). Renamed to `rgba16fCopyPSO` across all 4 occurrences in `MetalRTX.mm`.
- **Re-run static audit (`runtime/Sources/MetalRTX/`):**
  - `Embedded Cinema manifest OK: v2.1.0, profiles=['Low', 'Medium', 'High', 'Ultra']`
  - `mrtx_copy_fs signature OK: buffer(0) PostProcessUniforms`
  - `quadCopyPSO callers: 5, rgba16fCopyPSO callers: 1`
  - `clang++ -std=c++17 -Wall -Wextra -fsyntax-only MetalRTXShaders.h: OK` (struct sizes verified: `PP=48 Frame=368 Ext=592`)
  - **`RUNTIME STATIC AUDIT PASSED (6 files, 0 errors)`** (verified `"MetalRTX v0.5.2"`, `"v0.5.2"`, `[MetalRTX v0.5.2]`, `0` stale `v0.5.1`, `0` banned UI/ARC/blit/`typeof(` tokens, `0` file-scope `std::` variable globals, balanced C++/ObjC++/MSL delimiters)
- **`python3 -m unittest discover -s studio/tests -v`:** **`Ran 15 tests in 16.688s — OK`**
- **`git diff --stat`:** `6 files changed, 235 insertions(+), 51 deletions(-)` (no changes to `studio/` or `.github/workflows/build-runtime.yml`)

## Blockers / Limitations

- Pond OS has no local `xcrun` / `iPhoneOS.sdk`; full `arm64-apple-ios` compilation awaits pushing `main` to trigger `.github/workflows/build-runtime.yml`.
- If `SEUS-v11.0` outputs extreme HDR values (`~10,802x` when `AVERAGE_EXPOSURE == false`), Reinhard rolloff alone still compresses high values close to `0.9999` until `Pack Exposure` is lowered (e.g., `0.10x`–`0.25x`) or `AVERAGE_EXPOSURE` is enabled in the pack. On-device visual confirmation on iPad A16 will verify whether additional HDR pre-scaling is needed.

## Next Step

1. Review local commit on `main`, then run `git push origin main` to trigger `.github/workflows/build-runtime.yml` (`build-runtime` builds `MetalRTX.dylib` **`v0.5.2`** and `verify-studio-tests` runs on `ubuntu-latest`).
2. Inject `build/MetalRTX-v0.5.2.ipa` via `scripts/inject_dylib.py`, transfer via **LocalSend → LiveContainer**, and retest `ComplementaryReimagined`, `SEUS-Renewed`, `photon-src`, `SEUS-v11.0`, and `MetalRTX_Cinema v2.1.0` on iPad A16 (checking `seedMask=0x..` in `Documents/metalrtx_debug.txt` and tuning `Pack Exposure` + `Soft Tonemap`).
