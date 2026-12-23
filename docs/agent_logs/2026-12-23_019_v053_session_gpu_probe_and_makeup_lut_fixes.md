# Agent Log 019 — MetalRTX v0.5.3 & Studio v0.4.2: Session GPU Probe Logger, MakeUp Constant-Black Fix, SEUS-R 128×7680 LUT & Mipmap Support, and HDR Shoulder Tonemap

- **Date:** 2026-12-23
- **Model / Agent:** Gemini Helium (High)
- **Branch / Base Commit:** `main` (base `01c0e07`, local commit follows — **not pushed**)
- **Task:** Prompt 019 — Build a single-file full-session diagnostic log (`Documents/metalrtx_session_log.txt`) with an automatic 1-frame per-pass GPU pixel readback probe (`mrtx_probe_cs`), fix the 3 proven bugs (`MakeUp-UltraFast` constant-black `final.metal`, `SEUS-Renewed` `loaded=0/3` LUT path/size failure + mipmap sampling on `colortex6`, and `SEUS-v11.0` / HDR exposure flat-gray compression), and bump to **`Studio v0.4.2`** + **`MetalRTX v0.5.3`**.

## Root Causes Diagnosed & Fixed

1. **`MakeUp-UltraFast` constant-black `final.metal` (`Studio v0.4.2`):**
   - `shaders/common/final_fragment.glsl` declares `varying float exposure;` (computed in `final_vertex.glsl` via `texture2D(gaux3, vec2(0.5)).r`). `_default_for_varying()` returned `0.0`, so `blockColor *= vec3(0.0)` allowed `spirv-opt` to dead-code-eliminate all 5 texture inputs into `_mrtx_unused_tex_*` and emit `out.mrtx_fragData_0 = float4(0.0, 0.0, 0.0, 1.0);`.
   - **Fix (`studio/converter/glsl_patcher.py`):** Default `varying float` names containing `exposure`, `gamma`, `bright`, `gain`, `sky_luma`, or `visible` to `1.0` instead of `0.0`. Now `MakeUp-UltraFast` `final.metal` actively samples `_mrtx_tex_colortex1` and executes `custom_sigmoid`.
   - **Hard Validator Check (`studio/converter/validator.py`):** Fails validation if any `is_final` pass has `0` used texture inputs (all `_mrtx_unused_tex_*` or none) OR returns constant black `float4(0.0, 0.0, 0.0, 1.0)`.

2. **`SEUS-Renewed` `RippleAnimation1/2/3.png` `loaded=0/3` & Mipmap Sampling (`MetalRTX v0.5.3`):**
   - Inspecting the actual PNG files revealed `128 × 7680` sprite sheets (`983,040` px, `< 4 MB`), which tripped `loadPNGLut2D()`'s `w > 4096 || h > 4096` guard! (Also the older zip in `~/Downloads/SEUS-Renewed-v1_0_1.mclpack.zip` dated 20:47 lacked `textures/` before `Studio v0.4.1`.)
   - **Fix (`MRTXPackManager.mm`):** Raised `loadPNGLut2D()` limit to `w <= 16384 && h <= 16384 && (w * h) <= 16M` pixels, added `packDir/textures/<lastPathComponent>` fallback path lookup, and logged exact `LOADED (WxH) from <path>` vs `MISSING at <path>` / `DECODE_FAILED at <path>` into `metalrtx_session_log.txt`.
   - **Fix (`MRTXPackManager.h/.mm`, `MetalRTX.mm`):** Added `mipmappedColortexMask` (bits `0..7`) scanning compiled MSL for `_mrtx_tex_colortexN.sample(` with explicit non-zero `level(...)`. Allocates full mip chains ONLY for those `colortexN` slots and calls `[blit generateMipmapsForTexture:]` (`encodeGenerateMipmapsSafe`, zero `copyFromTexture:`) after each write so `SEUS-Renewed`'s `level(log2(min(W,H)))` auto-exposure reads true average luminance.

3. **HDR Exposure Flat-Gray Fix (`MetalRTXShaders.h`):**
   - Plain Reinhard `c / (1.0 + c)` compressed normal LDR `[0, 1]` sRGB inputs to `[0, 0.5]` gray.
   - **Fix:** In `mrtx_copy_fs` (when `u.fogIntensity > 0.5 && u.vignetteSharpen > 0.5`), apply ACES-style HDR shoulder compression **only** when `peak = max(c.r, max(c.g, c.b)) > 1.0`, leaving normal LDR `[0, 1]` scenes with full crisp contrast while rolling off extreme HDR highlights cleanly. Also noted that `SEUS-v11.0` clamps `powr(10802.0, 3.0)` inside `final.metal` itself when `AVERAGE_EXPOSURE == false`.

4. **Single-File Session Logger & Automatic 1-Frame GPU Pixel Probe (`MRTXPackManager.h/.mm`, `MetalRTXShaders.h`, `MetalRTX.mm`):**
   - Added `MRTXSessionLogReset()` (called fresh in `MetalRTXInit` with device model via `utsname`, iOS version, bundle ID/version) and bounded (1 MB) thread-safe `MRTXSessionLogAppend()` writing `Documents/metalrtx_session_log.txt`.
   - Logged one-time `[DISPLAY]` banner (drawable W×H, format, worldTarget W×H, discovered packs) and complete structured `[PACK]` block on every pack/profile compile (ID, version, profile, `poolMask`, `seedMask`, `mipMask`, `synth`, compile time, compile errors, every LUT check, and every pass input/output).
   - Added `mrtx_probe_cs` compute kernel (`access::read`, 5 sample points: center + 4 quadrants, zero sampler, zero raw blit) and `probePSO`, auto-triggered once per `compileToken` AND on `Dump Frame` (`manualProbeRequested()` atomic singleton).
   - Probes `worldColor`, `synth_gbuffer` (`C0`, `C1`, `C2`) / `gbufNormalWater`, live-seeded `C3..7`, every active pack pass, and `realDrawableColor` (if `MTLTextureUsageShaderRead` is set; otherwise notes `RenderTarget-only`), logging `[FRAME_UNIFORMS]`, `[BIND]` texture labels/WxH/mips, and async completion-handler `[PROBE <pack>/<profile>] PASS <idx> <pass_id> -> out=<target> (<WxH>) avgRGB=(...) min=... max=... nan=... inf=... [FLAG: OK|BLACK|BLOWN_OUT|HAS_NAN|HAS_INF]`.

## Files Modified

- `studio/__init__.py`, `studio/mclpack_convert.py`, `studio/server.py`, `studio/web/index.html`, `studio/Dockerfile`, `studio/README_WEB.md` (bumped to `0.4.2`)
- `studio/converter/preprocessor.py`, `studio/converter/msl_compiler.py`, `studio/converter/pipeline.py` (bumped to `0.4.2`)
- `studio/converter/glsl_patcher.py` (`_default_for_varying` exposure/gamma/bright/gain/sky_luma/visible → `1.0`, `v0.4.2`)
- `studio/converter/validator.py` (hard check rejecting `final` pass with 0 used texture inputs or constant black `float4(0.0, 0.0, 0.0, 1.0)`)
- `studio/tests/test_studio.py` (`import re`, updated `0.4.2`, added `test_exposure_varying_default_and_validator_rejects_black_final`)
- `runtime/Sources/MetalRTX/MetalRTXShaders.h` (ACES shoulder only when `peak > 1.0` in `mrtx_copy_fs`, `mrtx_probe_cs` compute kernel, `v0.5.3`)
- `runtime/Sources/MetalRTX/MRTXPackManager.h/.mm` (`MRTXSessionLogReset`/`Append`, `mipmappedColortexMask`, `compileToken`, `16384` PNG limit + `textures/` fallback, detailed LUT & `[PACK]` session log block, `v0.5.3`)
- `runtime/Sources/MetalRTX/MetalRTX.mm` (`probePSO`, `encodeProbeCheckpoint`, `encodeGenerateMipmapsSafe`, `deviceModelString`, `[DISPLAY]`/`[FRAME_UNIFORMS]`/`[BIND]`/`[PROBE]` session logging, `manualProbeRequested()` singleton, `[MetalRTX v0.5.3]`)
- `runtime/Sources/MetalRTX/MetalRTXMenu.h/.mm` (`"MetalRTX v0.5.3"` / `"v0.5.3"`)
- `PROGRESS.md`, `docs/agent_logs/2026-12-23_019_v053_session_gpu_probe_and_makeup_lut_fixes.md` (this file)

## Verification Results

- **`python3 -m py_compile ...`:** OK
- **`python3 -m unittest discover -s studio/tests -v`:** **`Ran 16 tests in 18.189s — OK`** *(after adding missing `import re` in `test_studio.py`)*
- **Real 5-pack sweep (`Studio v0.4.2`, `runtime_target=v0.5`):**

| Pack | `ok` | Converted | Failed | Validator Errors | Bundled LUTs | `final_used` | `final_unused` |
|---|---|---:|---:|---:|---:|---:|---:|
| `MakeUp-UltraFast-9_6` | `True` | `5` | **`0`** | **`0`** | **`5/5`** | **`2`** *(was `0`!)* | `4` |
| `SEUS-Renewed-v1_0_1` | `True` | `8` | **`0`** | **`0`** | **`3/3`** | `41` | `1` |
| `ComplementaryReimagined_r5_10_1` | `True` | `5` | **`0`** | **`0`** | **`3/3`** | `5` | `0` |
| `SEUS-v11_0` | `True` | `3` | **`0`** | **`0`** | `0/0` | `38` | `1` |
| `photon-src` | `True` | `26` | **`0`** | **`0`** | **`6/7`** | `10` | `7` |

- `MakeUp-UltraFast` `final.metal` verified sampling `_mrtx_tex_colortex1` with `custom_sigmoid` filmic tonemap (`powr(_119 / powr(powr(_119, 2.5) + 1.0, 0.4), 1.15)`).
- **Runtime `v0.5.3` static audit (`runtime/Sources/MetalRTX/`):**
  - `Embedded Cinema manifest OK: v2.1.0, profiles=['Low', 'Medium', 'High', 'Ultra']`
  - `clang++ -std=c++17 -Wall -Wextra -fsyntax-only MetalRTXShaders.h: OK`
  - **`RUNTIME STATIC AUDIT PASSED (6 files, 0 errors)`** (verified `"MetalRTX v0.5.3"`, `"v0.5.3"`, `[MetalRTX v0.5.3]`, `mrtx_probe_cs`, `MRTXSessionLogReset`/`Append`, `mipmappedColortexMask`, `w > 16384 || h > 16384`, `0` stale `v0.5.2`, `0` banned UI/ARC/`typeof(`/`copyFromTexture`/global-ctor tokens, balanced delimiters)

## Blockers / Limitations

- Pond OS has no local `xcrun` / `iPhoneOS.sdk`; full `arm64-apple-ios` compilation awaits pushing `main` to trigger `.github/workflows/build-runtime.yml`.
- Re-convert packs with **`Studio v0.4.2`** so `MakeUp-UltraFast` has the fixed `final.metal` and `SEUS-Renewed` has `textures/RippleAnimation1..3.png` bundled (the old `.mclpack.zip` in `~/Downloads/` predated LUT bundling).

## Next Step

1. Review local commit on `main`, then run `git push origin main` to trigger `.github/workflows/build-runtime.yml` (`build-runtime` builds `MetalRTX.dylib` **`v0.5.3`**, `verify-studio-tests` runs `16/16` tests on `ubuntu-latest`).
2. Re-convert packs with **`Studio v0.4.2`**, inject `build/MetalRTX-v0.5.3.ipa`, transfer via **LocalSend → LiveContainer**, test all 5 packs on iPad A16, and share `Documents/metalrtx_session_log.txt` for exact per-pass GPU diagnostics!
