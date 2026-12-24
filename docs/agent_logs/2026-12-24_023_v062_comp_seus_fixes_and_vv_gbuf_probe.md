# Agent Log 023 — `MetalRTX v0.6.2` + `MetalRTX Studio v0.5.2`

- **Date:** 2026-12-24
- **Model:** Gemini (Antigravity)
- **Branch / Base Commit:** `main` (base `689180f`, NOT pushed)
- **Status:** Complete (ready for review & push)

## Prompt Summary (Prompt 023)

Based on real iPad A16 `v0.6.1` testing (`HAZARD_RW_SAME_TEX=0`, `HAS_NAN=0`, `HAS_INF=0` across all 5 packs; `MakeUp-UltraFast` 60 FPS and `SEUS-v11.0` 52–60 FPS clean; `photon-src` 26/26 passes clean; Vibrant Visuals `metal_frame_dump.json` 70 passes / 2,037 draws revealing deferred G-Buffer `c0:RGBA16Uint, c1:RGBA8Unorm, c2:RGBA16Float + D32F_S8` and `2048×2048` `Depth32Float` shadow maps):
1. **Fix Complementary Reimagined** (`"Important Error: disable Anisotropic Filtering"`, upside-down error text, quarter-screen output).
2. **Fix SEUS-Renewed Terrain Wipe** (`o1:C6 = 0.0058` + blue sky / grey cloud dome replacing all terrain).
3. **Add read-only 1-frame `[VV_GBUF_PROBE]`** in `MetalRTX.mm` (strictly diagnostic during first-frame probe / `Dump Frame`; zero Vibrant Visuals dependency per `AGENTS.md` Rule #1).
4. **Bump runtime to `v0.6.2` and Studio to `0.5.2`**, add unit tests, run full 5-pack sweep + runtime static audit, log, update `PROGRESS.md`, and commit locally (do NOT push).

## Root Causes Verified Directly in Shader Sources

### 1. Complementary Reimagined (`ComplementaryReimagined_r5.10.1.zip`)
- **AF Error Overlay:** `studio/converter/glsl_patcher.py:1440-1441` emitted `#define MC_ANISOTROPIC_FILTERING 0`, while Complementary's `shaders/program/final.glsl:19` checks **`#ifdef MC_ANISOTROPIC_FILTERING`** (true even when value is `0`!), compiling `error_optifine_af.glsl` and `beginTextM` (`scale = 860.0`) into `final.metal` (`19,607 B`).
- **Upside-down text:** `beginTextM` in `final.glsl:90` uses OpenGL `texCoord.y` (`y=0` bottom), whereas `mrtx_fullscreen_vs` emits Metal UV (`y=0` top) so `MakeUp-UltraFast`, `SEUS-v11.0`, and `MetalRTX_Cinema` render upright. Keeping `mrtx_fullscreen_vs` top-left and removing `MC_ANISOTROPIC_FILTERING` eliminates the error text cleanly without flipping any working pack.
- **Quarter-screen output (`quadLuma=(0.089,0,0,0)`):** `composite4` intentionally renders a **packed bloom tile atlas** into `colortex3` (`BloomTile(2.0, (0,0))` covers `[0..0.25, 0..0.25]`). Because `composite5` failed to compile (`deferred_v06`), `composite6` read **`colortex3_composite4`** (the bloom atlas!) instead of full-screen scene color.
- **Why `composite5` and `deferred1` failed:**
  1. `glsl_patcher.py` emitted `const float inIceCaves = 0.0;` even though Complementary's `lib/uniforms.glsl` declares `float inIceCaves = 0.0;` inside the active `#else` branch of `#if MC_VERSION >= 260400`.
  2. `_VARYING_DECL_RE` only matched single-identifier `in`/`varying` lines, missing comma-separated declarations (`flat in vec3 upVec, sunVec;` in `composite5`, `flat in vec3 upVec, sunVec, eastVec;` in `deferred1`), causing `'location' : SPIR-V requires location for user input/output`.

### 2. SEUS-Renewed Terrain Wipe (`SEUS-Renewed-v1.0.1.zip`)
- **Primary wipe:** `MetalRTXShaders.h:639` wrote `matOut = float4(waterMask * 0.8, 0.0, isSky ? 1.0 : 0.0, 1.0)`. On **terrain** (`isSky == false`), `colortex3.b` (`composite.b`) was **`0.0`**, so `SEUS-Renewed` `composite2.fsh:420` decoded `materialID = 0` → **`mask.sky = 1.0`** on every terrain pixel and overwrote the entire 3D world with `atmosphere` + `CloudPlane(...)`!
- **FP16 exact-equality mismatch:** `SEUS-Renewed` `GetMaterialMask` (`composite.fsh:189`, `composite2.fsh:257`) uses `if (matID == ID)` expecting 8-bit UNORM rounding of `(id + 0.1) / 255.0`. In `RGBA16Float`, `1.0 / 255.0 * 255.0 = 0.9999847 != 1.0`.
- **Water skylight channel:** `composite2.fsh:1778-1781` reads `composite.g` as water's `mcLightmap.g`, which was `0.0`.
- **Note on `o1:C6 = 0.0058`:** `composite.fsh:811` writes `pow(light.rgb, 1.0 / 2.2)` where `fakeIndirect = 0.0` (unshadowed white fallback `shadowtex1`), and `_mrtx_powr(0.0, 1.0/2.2) = (1e-5)^0.4545 = 0.00535` (converted back by `BilateralUpsample` `pow(..., 2.2) ≈ 1e-5`). Previously `light.a` (`ao`) was also dropped because `GetSkyMask` evaluated `true` on terrain.

### 3. Regressions Caught & Fixed During Sweep
- Initial unconditional in-body skip for `custom_uniform_fallbacks` hid `ditherShift` in `MakeUp-UltraFast` (whose non-uniform decl sits under inactive `#if MC_VERSION < 11300`) and `light_dir` in `photon-src` (whose local `vec3 light_dir = ...;` sits inside a function body).
- Fixed cleanly with `_is_declared_in_active_branch()` in `glsl_patcher.py`: tracks `MC_VERSION` `#if/#elif/#else/#endif` against `12104` **and** requires `brace_depth == 0`.

## Files Changed

### Studio (`MetalRTX Studio v0.5.2`)
- `studio/converter/glsl_patcher.py`:
  - Removed `#ifndef MC_ANISOTROPIC_FILTERING / #define MC_ANISOTROPIC_FILTERING 0 / #endif`.
  - Expanded `_VARYING_DECL_RE` + loop to handle comma-separated `in`/`varying` declarations (`flat in vec3 upVec, sunVec, eastVec;`) and added `eastVec`/`rightVec`/`sunVec` direction defaults in `_default_for_varying`.
  - Added `_is_declared_in_active_branch()` (with `MC_VERSION = 12104` evaluation + `brace_depth == 0` guard) before emitting `custom_uniform_fallbacks`.
  - Rewrote `if (matID == ID)` → `if (abs(matID - float(ID)) < 0.5)` (`matid_float_tolerance` tag).
  - Bumped header comment to `v0.5.2`.
- Bumped Studio version `0.5.1` → `0.5.2` in `studio/__init__.py`, `studio/converter/msl_compiler.py`, `studio/converter/pipeline.py`, `studio/converter/preprocessor.py`, `studio/mclpack_convert.py`, `studio/server.py`, `studio/web/index.html`, `studio/Dockerfile`, `studio/README_WEB.md`.
- `studio/tests/test_studio.py`: updated version assertions to `"0.5.2"` and added `test_v052_comp_af_error_inicecaves_and_seus_matid_tolerance`.

### Runtime (`MetalRTX v0.6.2`)
- `runtime/Sources/MetalRTX/MetalRTXShaders.h`:
  - Fixed `matOut` in `mrtx_synth_gbuffer_frag`: `matIdNorm = isSky ? 0.0 : ((waterMask > 0.5) ? (6.0 / 255.0) : (1.0 / 255.0))`, `matGreen = (waterMask > 0.5) ? sl : 0.0`.
  - Bumped comments to `v0.6.2` (ABI untouched: `PP=48 Frame=368 Ext=592 Synth=64`).
- `runtime/Sources/MetalRTX/MetalRTX.mm`:
  - Added strictly read-only, zero-dependency 1-frame `[VV_GBUF_PROBE]` (lazy heap singletons, single relaxed atomic check on non-probe frames, auto-armed once on probe/frame 120 and re-armed on `Dump Frame`).
  - Detects Opaque G-Buffer (`c0:RGBA16Uint, c1:RGBA8Unorm, c2:RGBA16Float + D32F_S8`, `draws >= 10` before shadow0), Sun Shadow Cascade 0 (`0` color, `2048×2048 Depth32Float`, `draws >= 10`), and Post-Water G-Buffer (`3` color + `D32F_S8`, `draws >= 10` after shadow0).
  - Uses `1×1` blit copies into tiny `3 KB` `MTLStorageModeShared` staging buffers (ONLY after `orig_endEncoding`, skipping `Memoryless` / non-`Store` attachments safely; NEVER targets a drawable!).
  - Logs `VV_Gbuf_C0` (hex sky/terrain samples), `VV_Gbuf_C1`, `VV_Gbuf_C2` (IEEE-754 `vvHalfToFloat`), `VV_OpaqueDepth` vs `VV_PostWaterDepth` (`diffFromOpaque%`), and `VV_ShadowCascade0` (`casters%`) — or `[VV_GBUF_PROBE] mode=Standard (no deferred G-Buffer)` on Standard/Fancy frames.
  - Bumped banners/comments/NSLog to `v0.6.2`.
- Bumped `v0.6.1` → `v0.6.2` in `MRTXPackManager.h`, `MRTXPackManager.mm`, `MetalRTXMenu.h`, `MetalRTXMenu.mm`.

## Verification Output

1. **Runtime static audit + `clang++` ABI & half-float check:**
   - `ABI: PP=48 Frame=368 Ext=592 Synth=64` (0 warnings with `-std=c++17 -Wall -Wextra`), `vvHalfToFloat` vectors (`1.0`, `-1.0`, `0.5`, `0.0`) passed.
   - `AUDIT PASSED: 0 errors across 6 runtime files + Studio version checks` (`0` stale `v0.6.1`/`0.5.1`, `0` banned UI/ARC/`typeof(`/raw-string tokens, `copyFromTexture:` strictly limited to `toBuffer:` probe staging, balanced delimiters).
2. **Studio `py_compile` + unit tests (`python3 -m unittest discover -s studio/tests -v`):**
   - `Ran 20 tests in 38.344s — OK` (including `test_v052_comp_af_error_inicecaves_and_seus_matid_tolerance`).
3. **Final 5-pack `Studio v0.5.2` sweep (`--runtime-target v0.6`, temp dir cleaned up):**
   - `ComplementaryReimagined_r5.10.1.zip`: `success=True val_err=0`, **`converted: 7`** (up from `5` — `deferred1` & `composite5` unlocked, `composite6` chains from `colortex3_composite5`, `final.metal` = `9,682 B`, `has_860=False`), `47.5s`.
   - `SEUS-Renewed-v1.0.1.zip`: `success=True val_err=0`, **`converted: 8/8`** (`matid_float_tolerance` on both `composite` and `composite2`), `15.7s`.
   - `SEUS-v11.0.zip`: `success=True val_err=0`, `converted: 3`, `11.3s`.
   - `MakeUp-UltraFast-9.6.zip`: `success=True val_err=0`, `converted: 5`, `10.2s`.
   - `photon-src`: `success=True val_err=0`, `converted: 26`, `deferred_v05_compute: 9`, `skipped_by_profile: 1`, `311.8s`.
   - `FINAL 5-PACK SWEEP v0.5.2 PASSED: ZERO REGRESSIONS, 0 failures, 0 validator errors!`

## Blockers

- Pond OS has no local `xcrun` / `iPhoneOS.sdk`; `arm64-apple-ios` compilation of `MetalRTX.dylib` `v0.6.2` awaits GitHub Actions (`macos-15-intel`).
- Not pushed yet per user request (awaiting review).

## Next Step

1. After review, push `main` (`git push origin main`) to build `MetalRTX.dylib` `v0.6.2` in `.github/workflows/build-runtime.yml`.
2. Re-convert `ComplementaryReimagined_r5.10.1.zip` and `SEUS-Renewed-v1.0.1.zip` (and others) with `Studio v0.5.2` (`--runtime-target v0.6`), inject `build/MetalRTX-v0.6.2.ipa` via `scripts/inject_dylib.py`, transfer via **LocalSend → LiveContainer**, and confirm:
   - `ComplementaryReimagined` renders full-screen 3D world with zero AF error overlay (`composite5` active).
   - `SEUS-Renewed` renders real 3D terrain instead of sky/cloud dome (`matID=1` + `matid_float_tolerance`).
   - `[VV_GBUF_PROBE]` logs either `mode=Standard` (Standard/Fancy) or the full `C0/C1/C2/Depth/ShadowCascade0` dump (when user runs Vibrant Visuals with `Dump Frame`).
