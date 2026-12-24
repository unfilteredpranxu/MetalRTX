# Agent Log 024 — `MetalRTX v0.7.0` + `MetalRTX Studio v0.5.3`

- **Date:** 2026-12-24
- **Model:** Gemini (Antigravity)
- **Branch / Base Commit:** `main` (base `04a05b9`, NOT pushed)
- **Status:** Complete locally (awaiting review & push for `arm64-apple-ios` CI build)

## Prompt Summary (Prompt 024)

Target milestone: **`MetalRTX v0.7.0`** + **`MetalRTX Studio v0.5.3`**, using verified iPad A16 `v0.6.2` on-device data (`6/6` packs `0 NaN / 0 Inf / 0 skipped`; VV `metal_frame_dump.json` + `[VV_GBUF_PROBE]`):
1. **Task 1 — Optional Vibrant Visuals G-Buffer + Shadow Bridge (`MetalRTX v0.7.0`):**
   - Preserve Standard (Fancy) mode 100% untouched when VV is disabled.
   - Capture VV `C0 (RGBA16Uint)`, `C1 (RGBA8Unorm)`, `C2 (RGBA16Float)`, `VV_OpaqueDepth` (P10), `VV_PostWaterDepth` (P12), and `VV_ShadowArray` (`2048×2048 Depth32Float 2DArray` from P38 `fragTex[8]`) with a cached 2D slice-0 view (`newTextureViewWithPixelFormat:textureType:MTLTextureType2D:levels:slices:`).
   - Add `mrtx_vv_gbuffer_bridge_frag` (used instead of `synth_gbuffer` when VV is active) transforming VV world-space normals (`C2`) into view/world/octahedral space using `gbufferModelView`, keeping `C1` unlit albedo, wiring `VV_PostWaterDepth` → `depthtex0` and `VV_OpaqueDepth` → `depthtex1`, and guarding `shadowtex0`/`shadowtex1` behind an optional `VV Shadow Bridge` toggle (default OFF until P38 shadow matrix offset is confirmed).
   - Add one-shot `VV_Gbuf_C0_Hist` (sky / lit terrain / shaded terrain / water) and `VV_P38_FragBuf0` (offset, length, first 64 floats) dumps inside `[VV_GBUF_PROBE]`.
   - Display `[VV Active]` vs `[Standard]` clearly in the HUD pill.
2. **Task 2 — Fix 3 Verified Pack Bugs (`Studio v0.5.3`):**
   - `Photon deferred3` / `composite22` `QUAD_ANOMALY` + pink/peach top-left sky quadrant + `clouds.png` `MISSING` + trailing `colortex0` slots.
   - `ComplementaryReimagined` `composite4` / `composite5` (black sky & neon cyan/yellow block speckles at Bloom Strength `3.52` / Brightness `0.65`).
   - `SEUS-Renewed` giant dithered grey circular sky disc centered on the sun.
3. **Verification & Commit:** `clang++` ABI check + static audit, `studio/tests` + new regression tests, 5-pack real sweep, honest local `build/MetalRTX.dylib` toolchain check, log + `PROGRESS.md` + local commit (do NOT push).

> [!NOTE]
> **Architecture Rule #1 alignment:** Standard (Fancy) mode remains 100% self-contained with zero Vibrant Visuals dependency (`mrtx_synth_gbuffer_frag`, zero VV textures retained when VV is inactive). The new `mrtx_vv_gbuffer_bridge_frag` path is strictly opportunistic and optional when Bedrock's VV G-buffer signature is observed.

## Root Causes Verified Directly in Source Files

### 1. `Photon` Pink/Peach Top-Left Quadrant + `clouds.png` + Trailing `colortex0` Slots
- `shaders/program/d3_ao.fsh:84-93` intentionally writes half-res AO (`ao_render_scale = 0.5`) into the top-left `[0..0.5, 0..0.5]` quadrant of `colortex6` and `colortex14` (and `c22_copy_ao.fsh` copies `colortex6` directly), so `quadLuma=(0.426, 0, 0, 0)` on `deferred3`/`composite22` is expected.
- **Actual visual bug:** Because `composite` (volumetric fog) is `deferred_v05_compute`, `prior_buffer_outputs["colortex6"]` remained `colortex6_deferred3`. `shaders/program/c1_blend_layers.fsh:219-220` (`composite1`) bound that half-res AO buffer as `fog_transmittance = smooth_filter(colortex6, uv).rgb;`, multiplying full-screen sky by `0.426` in the top-left quadrant and `0.0` elsewhere — producing the sharp crosshair-aligned pink/peach quadrant split.
- **`clouds.png`:** `shaders/shaders.properties:422` specifies `texture.deferred.depthtex2 = minecraft:textures/environment/clouds.png`, a vanilla Minecraft resource absent from Photon's zip.
- **Trailing `colortex0` slots:** `deferred.metal`, `deferred1.metal`, and `composite1.metal` confirmed all trailing `colortex0` slots are `_mrtx_unused_tex_*` (e.g. `dhDepthTex`, `dhDepthTex1`, `vxDepthTexOpaque`, `vxDepthTexTrans`, `colortex15`, `colortex16`) emitted as unused optional parameters by `spirv-cross` — visually harmless.

### 2. `ComplementaryReimagined` Black Sky & Cyan/Yellow Speckles
- `shaders/lib/common.glsl:151` defines `#define BLOOM_STRENGTH 0.12 //[0.027 ... 0.28 0.32 10.00]`, including an Easter-egg `10.00` value in the slider range.
- `shaders/program/composite5.glsl:146` runs `color = mix(color, blur, bloomStrength);`. At `3.52` (`> 1.0`), `mix` extrapolates **`color * (-2.52) + blur * 3.52`**, driving the bright sky negative (clamped black) and pushing individual RGB channels out of gamut (neon cyan/yellow block speckles).
- `composite4` `quadLuma=(0.095, 0, 0, 0)` is expected (packed `BloomTile` atlas into `colortex3`, read cleanly by `composite5`).

### 3. `SEUS-Renewed` Giant Dithered Grey Circular Disc Centered on the Sun
- `studio/converter/glsl_patcher.py`'s `_default_for_varying()` returned unnormalized RGB color **`vec3(1.0, 0.94, 0.86)`** (`|v| = 1.617`) for `worldSunVector` and **`vec3(1.0, 0.95, 0.88)`** (`|v| = 1.635`) for `sunVector`, `lightVector`, and `worldLightVector`.
- In `composite2.fsh:722-741, 1939-1957` (`RenderSunDisc`), `dot(worldDir, worldSunVector)` reached `1.617`, exceeding `1.0 - 0.00195 = 0.99805` across a **104°-wide cone** (`acos(0.99805 / 1.617) = 51.9°` radius), flooding the sky with `sunDisc * 5000.0` (rendered after `0.0001` scale + gamma + `rand()` dithering as a giant dithered grey disc).

## Files Changed

### Studio (`MetalRTX Studio v0.5.3`)
- `studio/converter/glsl_patcher.py`:
  - Fixed `_default_for_varying()` so `vec3` direction varyings (`vector`/`dir`/`*vec`, excluding `color`/`tint`/`col`) return unit-length direction vectors (`vec3(0.3809, 0.8020, 0.4611)` for sun/light, `-...` for moon, `(0, 1, 0)` for up, `(1, 0, 0)` for east/right) while RGB color varyings remain colors.
  - Added `bloom_mix_clamped` rewrite: `mix(color, blur, bloomStrength)` → `mix(color, blur, clamp(bloomStrength, 0.0, 1.0))`.
  - Added `vl_fog_identity_fallback` rewrite for `composite1` when `prior_buffer_outputs["colortex6"].endswith("_deferred3")`: matches `(?:_mrtx_tex_)?colortex[67]` and sets `fog_transmittance = vec3(1.0);` / `fog_scattering = vec3(0.0);`.
  - Bumped header comment to `v0.5.3`.
- `studio/converter/properties_parser.py`: filtered outlier values `> 1.0` from `BLOOM*STRENGTH*` float options when `default_val <= 1.0` (`Complementary` `BLOOM_STRENGTH` max `10.00` → `0.32`).
- `studio/converter/pipeline.py`: tagged `minecraft:` LUT entries with `"source_type": "minecraft_builtin"`; bumped version to `0.5.3`.
- Bumped Studio version `0.5.2` → `0.5.3` across `studio/__init__.py`, `studio/converter/msl_compiler.py`, `studio/converter/preprocessor.py`, `studio/mclpack_convert.py`, `studio/server.py`, `studio/web/index.html`, `studio/Dockerfile`, `studio/README_WEB.md`.
- `studio/tests/test_studio.py`: updated version assertions to `"0.5.3"` and added `test_v053_seus_sun_dir_comp_bloom_clamp_and_photon_vl_fallback`.

### Runtime (`MetalRTX v0.7.0`)
- `runtime/Sources/MetalRTX/MetalRTXShaders.h`:
  - Added `mrtx_vv_gbuffer_bridge_frag` (reads VV `C0` `texture2d<uint>`, `C1` unlit albedo, `C2` world-space `[-1,1]` normals transformed via 48 B `mvRows` at `[[buffer(1)]]`, `vvOpaqueDepth`, and `vvPostWaterDepth`; writes 4-MRT `SynthGBufferOut` with genuine water mask and `matID` `0/1/6`).
  - Preserved exact ABI (`PP=48 Frame=368 Ext=592 Synth=64`). Bumped comments to `v0.7.0`.
- `runtime/Sources/MetalRTX/MetalRTXMenu.h` & `MetalRTXMenu.mm`:
  - Added `vvShadowBridgeEnabled` (persisted `com.metalrtx.vvShadowBridgeEnabled`, default `NO`) and `"VV Shadow Bridge"` switch in `Performance` tab.
  - Added `MetalRTXMenuSetVVActive(BOOL)` updating the HUD pill to `MRTX · <FPS> [VV Active]` (cyan text) vs `MRTX · <FPS> [Standard]`.
  - Bumped banner/badge/comments to `v0.7.0`.
- `runtime/Sources/MetalRTX/MRTXPackManager.h` & `MRTXPackManager.mm`:
  - Treated `minecraft:` LUT paths as `BUILTIN_FALLBACK` (eliminating false `MISSING` debug log spam for Photon `depthtex2` `clouds.png`).
  - Bumped banner/comments to `v0.7.0`.
- `runtime/Sources/MetalRTX/MetalRTX.mm`:
  - Added `VVLiveState` + `vvP38EncoderPtr()` lazy singletons (zero non-trivial C++ global constructors).
  - Opportunistically detects VV opaque G-buffer (`c0=RGBA16Uint, c1=RGBA8Unorm, c2=RGBA16Float, d=D32F_S8`), snapshots `VV_OpaqueDepth` (`R32F`) before water prepass (P12), snapshots `VV_PostWaterDepth` (`R32F`) before shadow cascades (P19+), tags P38 (`RG11B10Float`), updates `C0/C1/C2` refs from P38 `fragTex[1..3]`, and caches 2D slice-0 view `MRTX_VVShadowCascade0_2DView` from P38 `fragTex[8]` (`2048×2048 Depth32Float 2DArray`). Releases VV refs/views immediately when switching back to Standard mode.
  - Builds optional `vvGbufBridgePSO` (`Standard` mode unaffected if unavailable), invokes `encodeVVGBufferBridge` instead of `encodeSynthGBuffer` when `frame.vvActive`, copies `vvShadowSlice0View` → `vvShadowR32Tex` only when `vvShadowBridgeEnabled` is ON, wires `depthtex0`/`depthtex1` to VV depths and `shadowtex0`/`shadowtex1` to VV cascade 0 (guarded behind toggle).
  - Upgraded one-shot `[VV_GBUF_PROBE]` with `VV_Gbuf_C0_Hist` (sky / litTerr / shadedTerr / water) and `VV_P38_FragBuf0` (offset, length, first 64 floats in 16×4 layout).
  - Logged `vvBridge=%d vvShadows=%d` in `[UNIFORMS_FULL]` and bumped banners/NSLog to `v0.7.0`.

## Verification Output

1. **Pond OS toolchain check (honest status):**
   - `swift`: missing; `xtool`: missing; `xcrun`: missing; `clang`, `clang++`, `ld64.lld`: present.
   - Existing `build/MetalRTX.dylib` (`642K`, Mach-O 64-bit `arm64`, Dec 24 12:58) is the previous CI artifact (`ci_v062`); **a new `v0.7.0` `.dylib` cannot be compiled locally on Pond OS** and awaits `.github/workflows/build-runtime.yml` on `macos-15-intel`.
2. **Runtime static audit + `clang++` ABI check:**
   - `ABI: PP=48 Frame=368 Ext=592 Synth=64` (0 warnings with `-std=c++17 -Wall -Wextra`).
   - `AUDIT PASSED: 0 errors across 6 runtime files + Studio version checks` (`0` stale `v0.6.2`/`0.5.2`, `0` banned UI/ARC/`typeof(`/raw-string tokens, `copyFromTexture:` restricted to `toBuffer:` probe staging, balanced delimiters).
3. **Studio `py_compile` + unit tests (`python3 -m unittest discover -s studio/tests -v`):**
   - `Ran 21 tests in 41.013s — OK` (including `test_v053_seus_sun_dir_comp_bloom_clamp_and_photon_vl_fallback`).
4. **Final 5-pack `Studio v0.5.3` sweep (`--runtime-target v0.6`, temp dir cleaned up):**
   - `ComplementaryReimagined_r5.10.1.zip`: `success=True val_err=0`, `converted: 7`, `50.5s` (`composite5` has `bloom_mix_clamped`; `BLOOM_STRENGTH` range `{min: 0.027, max: 0.32, default: 0.12}`).
   - `SEUS-Renewed-v1.0.1.zip`: `success=True val_err=0`, `converted: 8/8`, `16.7s` (`composite2.metal` has unit `0.3809`; old `0.949999988, 0.879999995` count reduced to `4`, RGB color constants only).
   - `SEUS-v11.0.zip`: `success=True val_err=0`, `converted: 3`, `11.6s`.
   - `MakeUp-UltraFast-9.6.zip`: `success=True val_err=0`, `converted: 5`, `10.8s`.
   - `photon-src`: `success=True val_err=0`, `converted: 26`, `deferred_v05_compute: 9`, `skipped_by_profile: 1`, `335.3s` (`composite1` has `vl_fog_identity_fallback`; `depthtex2` `clouds.png` tagged `source_type: "minecraft_builtin"`).
   - `FINAL 5-PACK SWEEP v0.5.3 PASSED: 0 failures, 0 validator errors, 0 regressions!`

## Blockers

- Pond OS lacks `swift`, `xtool`, and `xcrun` / `iPhoneOS.sdk`, so compiling `MetalRTX.dylib` **`v0.7.0`** (`arm64-apple-ios`) requires pushing `main` to trigger `.github/workflows/build-runtime.yml` on `macos-15-intel`.
- Not pushed yet per request (awaiting review).

## Next Step (iPad A16 Test Plan)

1. Push `main` (`git push origin main`) to build `MetalRTX.dylib` **`v0.7.0`** via GitHub Actions, download to `build/MetalRTX.dylib`, and inject `build/MetalRTX-v0.7.0.ipa` (LocalSend → LiveContainer).
2. Re-convert `ComplementaryReimagined_r5.10.1.zip`, `SEUS-Renewed-v1.0.1.zip`, and `photon-src` with **`Studio v0.5.3`** (`--runtime-target v0.6`).
3. **Standard mode test:** confirm pill shows `[Standard]`, `Photon` crosshair pink/peach quadrant split is gone + no `clouds.png` `MISSING` warning, `Complementary` Bloom Strength max is `0.32` with zero black-sky/cyan-yellow speckles, and `SEUS-Renewed` giant grey sun disc is gone.
4. **Vibrant Visuals mode test + `Dump Frame`:** confirm pill shows `[VV Active]`, test with `VV Shadow Bridge` OFF (and optionally toggle ON), and share `Documents/metalrtx_session_log.txt` containing `VV_Gbuf_C0_Hist` and `VV_P38_FragBuf0` (first 64 floats) so `v0.7.1` can decode exact lightmap/material bitfields and align Bedrock's shadow cascade matrix.
