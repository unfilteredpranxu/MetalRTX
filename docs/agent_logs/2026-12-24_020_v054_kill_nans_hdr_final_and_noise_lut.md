# Agent Log 020 — MetalRTX v0.5.4 & Studio v0.4.3: Per-Pass NaN/Inf Sanitizer, Safe Metal Math, Validated Matrices, `RGBA16Float` HDR `final` & `noisetex`→`noise` LUT Binding

- **Date:** 2026-12-24
- **Model / Agent:** Gemini Helium (High)
- **Branch / Base Commit:** `main` (base `172c5b8`, local commit follows — **not pushed**)
- **Task:** Prompt 020 — Fix every single failure pinpointed by iPad A16's `Documents/metalrtx_session_log.txt` GPU pixel probe:
  - `ComplementaryReimagined` `composite4`, `SEUS-Renewed` `composite`, and `photon-src` `composite4` hitting `HAS_NAN`.
  - `SEUS-v11.0` `final` clipping to `BLOWN_OUT (1.000)` due to `BGRA8Unorm` clamping HDR before `mrtx_copy_fs`.
  - `MakeUp-UltraFast` `final` outputting black when `powr` hit negative/zero inputs or older `Studio v0.4.1` zip lacked the `exposure = 1.0` fix.
  - Corrupted `proj00 = -0.207 / 0.080` & `mv00 = -0.526` passed into `gbufferProjection` / `gbufferModelView`.
  - `noisetex` falling back to `MRTX_ShadowWhite1x1(1x1)` even when `noise.png` was bundled under sampler `"noise"`.

## Root Causes Diagnosed & Fixed

1. **Per-Pass NaN/Inf Sanitizer & Safe Metal Math (`Studio v0.4.3` — `studio/converter/msl_compiler.py`):**
   - Confirmed exact NaN sources in real packs: `Complementary` `composite4.metal` lines 137–317 (`powr(..., 0.25)`), `SEUS-Renewed` `composite.metal` lines 126, 229–230, 297, 548–549 (`sqrt(1.0 - x)`, `powr(neg, 1.5)`, `fast::normalize(zero)`).
   - Injected `_SAFE_MATH_HELPERS_MSL` into every generated `.metal` file:
     - `_mrtx_finite4(float4 v)` (`select(v, float4(0.0, 0.0, 0.0, 1.0), isnan(v) | isinf(v))`)
     - `_mrtx_powr(...)` (`pow(max(a, 1e-5f), b)` across scalar & vector overloads)
     - `_mrtx_sqrt(...)` (`sqrt(max(x, 0.0f))`)
     - `_mrtx_rsqrt(...)` (`rsqrt(max(x, 1e-8f))`)
     - `_mrtx_norm(...)` (zero-length-guarded `normalize`)
   - Wrapped every fragment output (`_mrtx_mrt_out.colorN = _mrtx_finite4(...)`, `return _mrtx_finite4(...)`) so NO pass can ever write a `NaN` or `Inf` into `colortex0..7`.
   - Rewrote `powr`/`fast::powr`, `sqrt`/`fast::sqrt`, `rsqrt`/`inversesqrt`/`fast::rsqrt`, and `normalize`/`fast::normalize` across both fragment body and helper functions.
   - Bumped Studio version to **`0.4.3`** across `studio/`.
   - Added `test_safe_math_wrappers_and_finite_return_sanitizer` in `studio/tests/test_studio.py` and updated `test_fragcoord_multiout_sampler_helper_and_skipped_profile_pass` to expect `return _mrtx_finite4(float4(out.`.

2. **Matrix Validation (`MetalRTX v0.5.4` — `runtime/Sources/MetalRTX/MetalRTX.mm`):**
   - Added `isValidProjection` (`0.35 < m[0], m[5] < 4.0 && fabsf(m[11]) > 0.01`) and `isValidOrthonormal3x3` (row lengths `0.85..1.15`, dot products `< 0.08`) inside `populateFrameAndExtendedUniforms`.
   - Falls back cleanly to our invertible 70° FOV perspective matrix (`near = 0.05f`, `far = 256.0f`, `aspect = W/H`) and identity `gbufferModelView` whenever Bedrock's Pass-3 buffer holds a rotated/non-diagonal matrix. (`fu.nearPlane = 0.025f` stays untouched for `MetalRTX_Cinema v2.1.0`.)

3. **`RGBA16Float` HDR `final` Pass & Extreme HDR Log/ACES Rolloff (`MRTXPackManager.mm`, `MetalRTXShaders.h`, `MetalRTXMenu.h/.mm`):**
   - For converted `.mclpack` packs (`!native_metal`), `isFinal` passes now compile and render into **`MTLPixelFormatRGBA16Float`** instead of `BGRA8Unorm`, preventing premature clamping before `mrtx_copy_fs`.
   - Widened `Pack Exposure` slider range to **`0.01` – `2.50`** (default `1.00`, lower clamp `0.005` in shader).
   - Added `if (peak > 20.0)` log/gamma compression ahead of the `peak > 1.0` ACES shoulder in `mrtx_copy_fs` (leaves normal LDR `[0..1]` contrast untouched while preserving color & detail in extreme HDR packs like `SEUS-v11.0`).

4. **`noisetex` → Loaded `noise` LUT Binding & Procedural Fallback (`MetalRTX.mm`):**
   - Added lazily initialized `256×256` deterministic xorshift32 `RGBA8Unorm` texture (`noise256Tex`, `@"MRTX_ProceduralNoise256"`).
   - Updated `resolvePackInputTexture` so `noisetex` / `noise` checks BOTH `"noisetex"` AND `"noise"` in the pack's loaded LUTs first before falling back to `MRTX_ProceduralNoise256` (never solid-white `MRTX_ShadowWhite1x1`).

## Files Modified

- `studio/__init__.py`, `studio/mclpack_convert.py`, `studio/server.py`, `studio/web/index.html`, `studio/Dockerfile`, `studio/README_WEB.md` (bumped to `0.4.3`)
- `studio/converter/preprocessor.py`, `studio/converter/glsl_patcher.py`, `studio/converter/pipeline.py` (bumped to `0.4.3`)
- `studio/converter/msl_compiler.py` (`_SAFE_MATH_HELPERS_MSL`, `_rewrite_safe_math`, `_mrtx_finite4` return/MRT sanitization, `v0.4.3`)
- `studio/tests/test_studio.py` (`0.4.3`, `test_safe_math_wrappers_and_finite_return_sanitizer`, `_mrtx_finite4` assertion update)
- `runtime/Sources/MetalRTX/MetalRTXShaders.h` (`peak > 20.0` log/ACES rolloff, `max(u.exposure, 0.005)`, `v0.5.4`)
- `runtime/Sources/MetalRTX/MRTXPackManager.h/.mm` (`RGBA16Float` `passFmt` for non-native `isFinal`, `v0.5.4`)
- `runtime/Sources/MetalRTX/MetalRTX.mm` (`noise256Tex`, `isValidProjection`, `isValidOrthonormal3x3`, `noisetex`/`noise` LUT resolution, `[MetalRTX v0.5.4]`)
- `runtime/Sources/MetalRTX/MetalRTXMenu.h/.mm` (`Pack Exposure` `0.01..2.50`, `"MetalRTX v0.5.4"` / `"v0.5.4"`)
- `PROGRESS.md`, `docs/agent_logs/2026-12-24_020_v054_kill_nans_hdr_final_and_noise_lut.md` (this file)

## Verification Results

- **`python3 -m unittest discover -s studio/tests -v`:** **`Ran 17 tests in 17.588s — OK`**
- **Real 5-pack sweep (`Studio v0.4.3`, `runtime_target=v0.5`):**

| Pack | `ok` | Converted | Failed | Validator Errors | Bundled LUTs | `_mrtx_finite4` | `raw_powr` | `raw_sqrt` *(helper def only)* |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| `MakeUp-UltraFast-9_6` | `True` | `5` | **`0`** | **`0`** | **`5/5`** | `15` | **`0`** | `20` *(4 × 5 files)* |
| `SEUS-Renewed-v1_0_1` | `True` | `8` | **`0`** | **`0`** | **`3/3`** | `21` | **`0`** | `32` *(4 × 8 files)* |
| `ComplementaryReimagined_r5_10_1` | `True` | `5` | **`0`** | **`0`** | **`3/3`** | `11` | **`0`** | `20` *(4 × 5 files)* |
| `SEUS-v11_0` | `True` | `3` | **`0`** | **`0`** | `0/0` | `6` | **`0`** | `12` *(4 × 3 files)* |
| `photon-src` | `True` | `26` | **`0`** | **`0`** | **`6/7`** | `58` | **`0`** | `104` *(4 × 26 files)* |

- **Runtime `v0.5.4` static audit:** **`RUNTIME STATIC AUDIT PASSED (6 files, 0 errors)`** (`clang++ -std=c++17 -Wall -Wextra -fsyntax-only` on `MetalRTXShaders.h`, `0` stale `v0.5.3`, `0` banned UI/ARC/`typeof(`/`copyFromTexture`/global-ctor tokens, balanced delimiters).

## Blockers / Limitations

- Pond OS has no local `xcrun` / `iPhoneOS.sdk`; full `arm64-apple-ios` compilation awaits pushing `main` to trigger `.github/workflows/build-runtime.yml`.
- All 5 shader packs MUST be re-converted with **`Studio v0.4.3`** so `_mrtx_finite4`, `_mrtx_powr`/`_mrtx_sqrt`/`_mrtx_norm`, and `MakeUp`'s `exposure = 1.0` fix are baked into every `.metal` file.

## Next Step

1. Review local commit on `main`, then run `git push origin main` to trigger `.github/workflows/build-runtime.yml` (`build-runtime` builds `MetalRTX.dylib` **`v0.5.4`**, `verify-studio-tests` runs `17/17` tests on `ubuntu-latest`).
2. Re-convert all 5 packs with **`Studio v0.4.3`**, inject `build/MetalRTX-v0.5.4.ipa`, transfer via **LocalSend → LiveContainer**, test on iPad A16, and check the updated `Documents/metalrtx_session_log.txt` for `OK` across all passes!
