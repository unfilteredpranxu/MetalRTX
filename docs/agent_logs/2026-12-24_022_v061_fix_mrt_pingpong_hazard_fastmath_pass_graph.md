# Agent Log 022 — `MetalRTX v0.6.1` + `MetalRTX Studio v0.5.1`

- **Date:** 2026-12-24
- **Model:** Gemini (Antigravity)
- **Branch / Base Commit:** `main` (base `1876fdc`, NOT pushed)
- **Status:** Complete (ready for review & push)

## Prompt Summary (Prompt 022)

Implement `MetalRTX v0.6.1` and `MetalRTX Studio v0.5.1` based on real iPad A16 (`iPad15,7`, iOS `27.4.0`, `2360×1640`) `v0.6.0` Ultimate Log testing:
1. **Fix Bug #1 — MRT Ping-Pong Read/Write Hazard (`MetalRTX.mm`):** resolve and bind all input `colortex` textures from current read slot `pingFlip[slot]`, assign all output attachments to opposite write slot `!pingFlip[slot]`, flip only after encoding, and append `[HAZARD_RW_SAME_TEX]` on `[BIND]` if any input pointer ever equals an output attachment pointer.
2. **Fix Bug #2 — `Complementary` `nan=192`, `photon-src` `inf=126`, & Restore `fastMathEnabled = YES` (`studio/` + `MRTXPackManager.mm`):** sanitize all shader output paths (including MRT struct returns, helper math, `pow`/`exp`/`exp2`, FP16 overflow `±65000.0`) using fast-math-proof IEEE-754 bitmask helpers, and restore `opts.fastMathEnabled = YES`.
3. **Clean Defaults & Probe Accuracy (`MetalRTX.mm`, `MetalRTXMenu.mm`):** default `SS Shadows` to OFF on first launch (with one-shot migration, still user-toggleable), and suppress false `[FLAG: BLOWN_OUT]` on `ss_shadow`.
4. **Add 1-Frame `[PASS_GRAPH]` Summary (`MetalRTX.mm`):** log every `MTLRenderCommandEncoder` pass submitted during the probe-triggered frame (index, label, color attachment count + formats + `WxH`, depth format + `WxH`, load/store actions, draw count) with zero overhead on non-probe frames.
5. **Version Bumps & Hard Rules:** bump runtime to `v0.6.1` and Studio to `0.5.1`; obey all hard rules in `AGENTS.md`.

## Root Causes Confirmed

1. **MRT Read/Write Ping-Pong Hazard (`MetalRTX.mm`):** In `executePackOnCommandBuffer`, the MRT output loop wrote `outputs[ctKey] = writeTex` **before** input resolution, and `resolvePackInputTexture` checked `passOutputs[inputName]` before `activeColortex[cSlot]`. Every MRT pass reading and writing `colortexN` therefore bound `writeTex` (`MRTX_ColortexN_B`) as both input and output attachment.
2. **`Complementary` `composite4` / `composite7` `nan=192` (`MRTXPackManager.mm`):** Both `composite4` and `composite7` declare `"pixel_format": "bgra8"` and `"output_targets": ["colortex3"]` (`is_final: false`). `MRTXPackManager.mm` only forced `MTLPixelFormatRGBA16Float` for `isMRT` or non-native `isFinal`, so those passes compiled PSOs with `BGRA8Unorm` while rendering into `RGBA16Float` `colortexPingA/B[3]`.
3. **`photon-src` `deferred2` `C12` `inf=126` & Fast-Math-Stripped `isnan()` (`studio/converter/msl_compiler.py`):** Huge FP32-finite cloud distances (`> 65504.0`) overflowed `RGBA16Float` to `half(+Inf)`, and Metal's `fastMathEnabled = YES` can optimize away standard `isnan()`/`isinf()`.
4. **4–5× FPS Regression (`MRTXPackManager.mm`):** `fastMathEnabled = NO` severely slowed converted Java shaders on A16 without eliminating the NaN/Inf bugs.

## Files Changed (17)

### Runtime (`MetalRTX v0.6.1`)
- `runtime/Sources/MetalRTX/MRTXPackManager.h` — bumped comment to `v0.6.1`.
- `runtime/Sources/MetalRTX/MRTXPackManager.mm`:
  - Restored `const BOOL useFastMath = YES;` for all packs.
  - Added `writesColortexPool` check so single-target non-final non-native passes targeting `colortex0..15` also compile with `MTLPixelFormatRGBA16Float`.
  - Bumped header and fallback session log banner to `v0.6.1`.
- `runtime/Sources/MetalRTX/MetalRTXShaders.h` — bumped comments to `v0.6.1` (ABI untouched: `PP=48`, `Frame=368`, `Ext=592`, `Synth=64`).
- `runtime/Sources/MetalRTX/MetalRTXMenu.h` — bumped comments to `v0.6.1`, updated `ssShadowsEnabled` default comment to `NO`.
- `runtime/Sources/MetalRTX/MetalRTXMenu.mm`:
  - Bumped `kMRTXVersionBanner` (`"MetalRTX v0.6.1"`) and `kMRTXVersionBadge` (`"v0.6.1"`).
  - Defaulted `ssShadowsEnabled = NO` in `g_settings` and `defaultSettingsSnapshot()`, with one-shot `NSUserDefaults` migration key `com.metalrtx.v061SSDefaulted` so upgrading users start with SS Shadows OFF without wiping other settings.
- `runtime/Sources/MetalRTX/MetalRTX.mm`:
  - Fixed `ActiveWorldFrame::settings` default `ssShadowsEnabled` to `NO`.
  - Fixed `resolvePackInputTexture` so chained `colortexN_<pass>` keys resolve first via `passOutputs`, while canonical `colortex0..15` / legacy aliases always resolve via `activeColortex[]`.
  - Standardized `pingFlip[slot]` invariant (`false` = read `PingA` / write `PingB`, `true` = read `PingB` / write `PingA`) across `synth_gbuffer`, `seedLive`, MRT, and single-target passes.
  - Reordered `executePackOnCommandBuffer` pass execution to: (a) resolve all inputs first into `resolvedInputs`, (b) assign all output attachments to `!pingFlip[slot]` (with `writeTex.pixelFormat == cp.outputPixelFormat` guard on single-target pool writes), (c) bind, run pointer-equality check appending `[HAZARD_RW_SAME_TEX]` on any input/output aliasing, draw, end encoding, and (d) only after `[enc endEncoding]` publish `activeColortex[slot]`, store named `outputs[@"colortexN_<pass>"]` (never overwriting canonical `"colortexN"`), regenerate mipmaps, and flip `pingFlip[slot]` once per unique slot (`slotFlipped[16]`).
  - Suppressed false `[FLAG: BLOWN_OUT]` on `ss_shadow` checkpoints.
  - Added zero-overhead 1-frame `[PASS_GRAPH]` recorder using lazy heap singletons (`passGraphArmed`, `passGraphRecording`, `passGraphMutex`, `passGraphEntries`, `passGraphEncMap`, `passGraphTag`), capturing both swizzled MCPE passes (`mrx_renderCommandEncoderWithDescriptor`, 6 `mrx_draw*` hooks, `mrx_endEncoding`) and internal `MRTX_*` passes (`encodeFullscreenPass`, `encodeSynthShadow`, `encodeSynthGBuffer`, `encodeClearColorTexture`, pack passes), flushed asynchronously on `onFrameBoundaryPresent`.
  - Bumped startup banner and `NSLog` to `MetalRTX v0.6.1`.

### Studio (`MetalRTX Studio v0.5.1`)
- `studio/converter/msl_compiler.py`:
  - Added fast-math-proof IEEE-754 integer bitmask helpers `_mrtx_clean1/2/3/4` (`(bits & 0x7F800000u) == 0x7F800000u` + `clamp(..., -65000.0f, 65000.0f)`).
  - Upgraded `_mrtx_finite4` to bitmask + `[-65000.0f, 65000.0f]` FP16-safe clamp.
  - Upgraded `_mrtx_powr`, `_mrtx_sqrt`, `_mrtx_rsqrt`, `_mrtx_norm`, `_mrtx_log`, `_mrtx_log2`, `_mrtx_acos`, `_mrtx_asin` and added clamped `_mrtx_exp` (`[-80, 10]`) and `_mrtx_exp2` (`[-80, 15]`); rewrote `pow`/`exp`/`exp2` (and `fast::` variants) in `_rewrite_safe_math()`.
  - Bumped generated MSL header comment to `Studio v0.5.1`.
- Bumped Studio version `0.5.0` → `0.5.1` across `studio/__init__.py`, `studio/converter/glsl_patcher.py`, `studio/converter/preprocessor.py`, `studio/converter/pipeline.py`, `studio/mclpack_convert.py`, `studio/server.py`, `studio/web/index.html`, `studio/Dockerfile`, `studio/README_WEB.md`.
- `studio/tests/test_studio.py`:
  - Updated version assertions to `"0.5.1"`.
  - Added `test_v051_fastmath_proof_bitmask_fp16_mrt_sanitizer`.

## Verification Output

1. **Runtime static audit + `clang++` ABI check:**
   - `ABI: PP=48 Frame=368 Ext=592 Synth=64` (0 warnings with `-std=c++17 -Wall -Wextra`).
   - All 6 runtime files balanced (`{}`, `()`, `[]`), required `v0.6.1` / `com.metalrtx.v061SSDefaulted` / `HAZARD_RW_SAME_TEX` / `[PASS_GRAPH` / `isEqualToString:@"ss_shadow"` / `const BOOL useFastMath = YES;` / `BOOL writesColortexPool` present.
   - Zero banned UI/ARC/typeof/raw-blit/raw-string hits; only 2 historical comment matches (`MetalRTX.mm:6` `"NO CydiaSubstrate"`, `MRTXPackManager.mm:1942` `"(v0.6.0 proved fastMath=NO cut A16 FPS 4-5x)"`).
   - Note: `studio/converter/gbuffer_analyzer.py:1` retains historical docstring `(Studio v0.5.0)`.
2. **Studio `py_compile` + unit tests (`python3 -m unittest discover -s studio/tests -v`):**
   - `Ran 19 tests in 35.362s — OK` (including `test_v051_fastmath_proof_bitmask_fp16_mrt_sanitizer`).
3. **Real 5-pack `Studio v0.5.1` sweep (`--runtime-target v0.6`, temp dir cleaned up):**
   - `ComplementaryReimagined_r5.10.1.zip`: `success=True val_err=0` (`converted: 5`, `deferred_v05_compute: 5`, `deferred_v06: 2`, `35.2s`)
     - `composite4`: `fmt=bgra8 out=['colortex3'] is_final=False`, `finite4=2 exp=4 powr=13`
     - `composite7`: `fmt=bgra8 out=['colortex3'] is_final=False`, `finite4=2 exp=4 powr=7`
   - `SEUS-Renewed-v1.0.1.zip`: `success=True val_err=0` (`converted: 8`, `10.3s`)
   - `SEUS-v11.0.zip`: `success=True val_err=0` (`converted: 3`, `6.4s`)
   - `MakeUp-UltraFast-9.6.zip`: `success=True val_err=0` (`converted: 5`, `9.0s`)
   - `photon-src`: `success=True val_err=0` (`converted: 26`, `deferred_v05_compute: 9`, `skipped_by_profile: 1`, `218.8s`)
     - `deferred2.metal`: `finite4=3 clamp65k=25 as_type_u4=2`
   - Result: `5-PACK SWEEP PASSED: 0 failures, 0 validator errors, bitmask+FP16 sanitizer present in every .metal!`

## Blockers

- Pond OS has no local `xcrun` / `iPhoneOS.sdk`; `arm64-apple-ios` compilation of `MetalRTX.dylib` `v0.6.1` awaits GitHub Actions (`macos-15-intel`).
- Not pushed yet per workflow discipline (awaiting user review).

## Next Step

1. After review, push `main` (`git push origin main`) to trigger `.github/workflows/build-runtime.yml` (`MetalRTX.dylib` `v0.6.1`) and `verify-studio-tests`.
2. Re-convert the 5 packs with `Studio v0.5.1` (`--runtime-target v0.6`), inject `build/MetalRTX-v0.6.1.ipa` via `scripts/inject_dylib.py`, transfer via **LocalSend → LiveContainer**, and inspect `Documents/metalrtx_session_log.txt` for:
   - `0` `[HAZARD_RW_SAME_TEX]` tags on `[BIND]`
   - `0` `HAS_NAN` / `HAS_INF` across `Complementary` `composite4`/`composite7` and `photon-src` `deferred2`
   - Full FPS recovery with `fastMath=1` and `ssShadows=0` default
   - Clean `[PASS_GRAPH]` listing for `v0.7.0` planning
