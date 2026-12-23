# Agent Log 021 — MetalRTX v0.6.0 & Studio v0.5.0: Pack-Aware `gbufferContract`, 16-Slot Lazy Pool, `fastMathEnabled=NO`, Half-Res SS Shadows & Deep Per-MRT Session Probe

- **Date:** 2026-12-24
- **Model / Agent:** Gemini Helium (XHigh)
- **Branch / Base Commit:** `main` (base `e35a417`, local commit follows — **not pushed**)
- **Task:** Prompt 021 — Deeply inspect all 5 real shader packs in `~/Downloads/`, then upgrade to **`Studio v0.5.0`** and **`MetalRTX v0.6.0`** fixing all 5 architectural issues proved by iPad A16's `v0.5.4` `metalrtx_session_log.txt`, plus upgrading `Documents/metalrtx_session_log.txt` into a zero-guesswork deep diagnostic log.

## Phase 0 — Mandatory Deep Inspection Findings (Zero Guessing)

| Pack | Exact Root Cause Found in Real Source | Exact G-Buffer Layout Read |
|---|---|---|
| **`ComplementaryReimagined_r5.10.1.zip`** | 1) `MTLCompileOptions.fastMathEnabled = YES` optimizes `isfinite()`/`isnan()`/`isinf()` inside `_mrtx_finite4` away, leaving `composite4` `nan=5`. <br>2) `program/composite4.glsl` lines 27/58/69 (`pow(bloom/128, 0.25)`, `previousPosition.xy/previousPosition.w`, `colortex14` aliased onto `colortex0`). | `world0/gbuffers_terrain.fsh` (`DRAWBUFFERS:064`): `colortex0` = color, `colortex4` = world normal (`mat3(gbufferModelViewInverse) * normalM`), `colortex6` = `(smoothnessD, materialMask, skyLightFactor, 1.0)`. |
| **`SEUS-Renewed-v1.0.1.zip`** | `composite.fsh` line 178 calls `GetSkylight() = texture2DLod(gdepth, coord, 0).g` (`colortex1.g`). Old `synth_gbuffer` wrote `(0.0095, 0, 0, 1.0)` on terrain → `skyLight = 0` pitch-black silhouettes! Line 165 `Contrast()` also divides `color / length(color)` without zero guard. | `gbuffers_terrain.fsh` (`DRAWBUFFERS:0123`): `colortex0` = albedo, `colortex1` (`gdepth`) = `(mcLightmap.x [torch], mcLightmap.y [skylight], emissive, parallaxShadow)`, `colortex2` (`gnormal`) = `(normalEnc.xy, blockLight.x, alpha)`, `colortex3` = `(smoothness, metallic, matID, alpha)`. |
| **`MakeUp-UltraFast-9.6.zip`** | `common/deferred_fragment.glsl` line 109 reads **`colortex1`** (`vec4 blockColor = texture2DLod(colortex1, texcoord, 0)`) and writes `DRAWBUFFERS:14` (never reads `colortex0`). Old `synth_gbuffer` overwrote `colortex1` with `(0.0095, 0, 0, 1.0)`, erasing terrain completely. | `world0/gbuffers_terrain.fsh` + `deferred`: `colortex1` = primary scene color, `colortex2` = normal/mask, `colortex0` = aux/bloom. |
| **`SEUS-v11.0.zip`** | `final.fsh` lines 652–667: when `AVERAGE_EXPOSURE` is disabled, `CalculateExposure()` multiplies `color.rgb *= 350.0` (after `* 0.617`), line 659 multiplies `color *= 50.0 * BRIGHTNESS_LEVEL` (`10,802x`), then line 667 clamps `[0, 1]` **inside `final.fsh` itself** before `mrtx_copy_fs` ever sees it. | `gbuffers_terrain.fsh` (`DRAWBUFFERS:01235`): `colortex0` = albedo, `colortex1` = `(matID, lightmap.r, lightmap.b, 1.0)` (`"gb"`), `colortex2`/`colortex5` = normal (`frag2`). |
| **`photon-src`** | 1) Uses **`colortex0..15`** (`colortex8..15` aliased onto `colortex0`/`GbufNormalWater` in old 8-slot pool!). <br>2) `program/c4_taa_exposure.fsh` lines 100/312: `reinhard_inverse(rgb) = rgb / (1.0 - rgb)` produces `Inf` when `rgb >= 1.0`, which `_mrtx_finite4` turns to `BLACK (0,0,0,1)`. | `world0/gbuffers_terrain.fsh` / `gbuffers_all_solid.fsh` (`RENDERTARGETS: 1,2`): packed octahedral normals + light levels; `deferred`/`composite` chain uses `colortex0` as scene color. |

## Detected `gbufferContract` Table (Verified by `studio/converter/gbuffer_analyzer.py`)

| Pack | `sceneColorSlot` | `normalSlot` (`encoding`) | `lightmapSlot` (`channels`) | `materialSlot` | `recommendedExposure` | `sourceHint` |
|---|---:|---|---|---:|---:|---|
| `ComplementaryReimagined_r5.10.1.zip` | `0` | `4` (`world_01`) | `6` (`ba`) | `6` | `1.0` | `world0/gbuffers_terrain.fsh` |
| `SEUS-Renewed-v1.0.1.zip` | `0` | `2` (`octahedral`) | `1` (`rg`) | `3` | `1.0` | `gbuffers_terrain.fsh` |
| `MakeUp-UltraFast-9.6.zip` | **`1`** | `2` (`view_01`) | `0` (`rg`) | `-1` | `1.0` | `world0/gbuffers_terrain.fsh` |
| `SEUS-v11.0.zip` | `0` | `5` (`view_01`) | `1` (`gb`) | `1` | **`0.9`** | `gbuffers_terrain.fsh` |
| `photon-src` | `0` | `1` (`octahedral`) | `2` (`rg`) | `-1` | `1.0` | `world0/gbuffers_terrain.fsh` |

## Phase 1–3 Changes Implemented

### `Studio v0.5.0` (`studio/`)
- **New `studio/converter/gbuffer_analyzer.py`:** statically inspects Overworld `gbuffers_terrain` (or `gbuffers_all_solid` / `solid_blocks_fragment`), early `deferred`/`composite` passes, and `final.fsh` to emit `gbufferContract` in both `manifest.json` and `conversion_report.json`. Fixed `contents.files` string handling and `\*=?\s*50\.0` regex after our test caught both.
- **`studio/converter/contract.py`:** added `"v0.6"` (`RUNTIME_TARGETS = ("v0.6", "v0.5", "v0.4")`, `DEFAULT_RUNTIME_TARGET = "v0.6"`, `MAX_COLOR_TEX_SLOTS = 16`).
- **`studio/converter/glsl_patcher.py`:** enabled MRT for `("v0.5", "v0.6")`, clamped `reinhard_inverse(rgb)` denominator to `max(1.0 - rgb, vec3(1e-3))` (fixes `photon-src` `c4` `Inf` → `BLACK`), and normalized legacy desktop-HDR pre-tonemap gain (`color.rgb *= 350.0` → `1.0`, `color *= 50.0 *` → `1.5 *`, tagged `tone_gain_normalized`) so `SEUS-v11.0` no longer clamps `10,802x` to white inside `final.metal`.
- **`studio/converter/msl_compiler.py`:** added `_mrtx_log`, `_mrtx_log2`, `_mrtx_acos`, and `_mrtx_asin` (scalar + `float2/3/4` overloads) alongside `_mrtx_finite4`, `_mrtx_powr`, `_mrtx_sqrt`, `_mrtx_rsqrt`, `_mrtx_norm`.
- Bumped version to **`0.5.0`** across `studio/` (`__init__.py`, `mclpack_convert.py`, `server.py`, `web/index.html`, `Dockerfile`, `README_WEB.md`, `pipeline.py`, `preprocessor.py`, `glsl_patcher.py`, `msl_compiler.py`).

### `MetalRTX v0.6.0` (`runtime/Sources/MetalRTX/`)
- **`MRTXPackManager.h/.mm`:**
  - Added `MRTXGBufferContract` parsed from `manifest.json` (with safe defaults for older `v0.5` packs).
  - Disabled fast-math on converted packs (`opts.fastMathEnabled = [info.packType isEqualToString:@"native_metal"] ? YES : NO;`) so Metal actually executes `isfinite()`/`isnan()`/`isinf()` inside `_mrtx_finite4`, tracking `fastMathUsed`.
  - Expanded lazy ping-pong colortex pool from 8 to **16 slots (`colortex0..15`)** via 32-bit `referencedColortexMask`, `seedColorMask`, and `mipmappedColortexMask` (0 MB extra VRAM for packs using ≤8 slots), also allocating all `gbufferContract` slots.
  - Calls `MetalRTXMenuApplyPackDefaults` once per newly selected converted pack.
- **`MetalRTXShaders.h`:**
  - Preserved `PP=48 B`, `Frame=368 B`, `Ext=592 B`; added `MRTXSynthGBufferUniforms` (**`64 B`**, field-for-field scalar matching between C++ and MSL so `sunViewX/Y/Z` avoids `float3` alignment skew).
  - Added half-res **`mrtx_synth_shadow_frag`** (10-step screen-space directional shadow raymarcher with procedural noise jitter).
  - Upgraded **`mrtx_synth_gbuffer_frag`** to 4 MRT outputs (`outScene`, `outLightmap`, `outNormal`, `outMaterial`), writing real outdoor skylight (`~0.95` daytime, modulated by `worldTime`/`rainStrength`/`ssShadow`) in `lightmapChannelsMode` (`rg`/`gb`/`ba`/`a`), smooth 4-tap view/world/octahedral normals, and subtle SS directional shading on terrain.
  - Upgraded **`mrtx_probe_cs`** to a `16×12` stratified grid outputting 7 `float4`s per checkpoint (`avgRGBA`, `minRGBA`, `maxRGBA`, `skyRGB+cnt`, `terrRGB+cnt`, `nan/inf/neg/valid`, `quadLuma`), plus **`mrtx_depth_probe_cs`** (`depth2d`) and **`mrtx_tex_depth_probe_cs`** (`R32Float` `texture2d`).
- **`MetalRTX.mm`:**
  - Allocated `ssShadowPSO`, `ssShadowTex` (half-res), `synthDiscardTex` (unique sink preventing Metal MRT attachment aliasing when `lightmapSlot`/`normalSlot`/`materialSlot` overlap), `depthProbePSO`, `texDepthProbePSO`, and 4-attachment `synthGBufferPSO`.
  - Expanded runtime pool indexing (`activeColortex[16]`, `pingFlip[16]`, `writtenSlots[16]`, `parseColortexSlotRuntime < 16`).
  - Added `dimensionOverride` (`0=Auto, 1=Overworld, 2=Nether, 3=End`) tinting.
  - Upgraded `Documents/metalrtx_session_log.txt` with **`[DEPTH_PROBE]`**, **`[UNIFORMS_FULL]`**, **`[BIND]`** (inputs + MRT outputs with pixel formats), per-MRT-output **`[PROBE]`** (`avgRGBA`, `minRGB`/`maxRGB`, `minA`/`maxA`, `skyRGB`, `terrRGB`, `quadLuma`, `nan`/`inf`/`neg`, auto-flags `OK|HAS_NAN|HAS_INF|ALL_BLACK|TERRAIN_BLACK|SKY_BLACK|BLOWN_OUT|QUAD_ANOMALY|ALPHA_ZERO`), and **`[POST_COPY]`** (matching `mrtx_copy_fs` using `peak = maxRGB`).
- **`MetalRTXMenu.h/.mm`:**
  - Added `ssShadowsEnabled` (default `YES`) and `dimensionOverride` (`Auto / OW / Nether / End`), `MetalRTXMenuApplyPackDefaults`, persisted in `NSUserDefaults`, and bumped `"MetalRTX v0.6.0"` / `"v0.6.0"`.

## Verification Results

- **`python3 -m unittest discover -s studio/tests -v`:** **`Ran 18 tests in 24.248s — OK`** *(after fixing `contents.files` `str` handling + `\*=?\s*50\.0` + `color(?:\.rgb)?` regex)*.
- **5-pack sweep (`Studio v0.5.0`, `--runtime-target v0.6`):** `ComplementaryReimagined` (`5` conv), `SEUS-Renewed` (`8` conv), `MakeUp-UltraFast` (`5` conv), `SEUS-v11.0` (`3` conv + `tone_gain_normalized`), `photon-src` (`26` conv) — **`0` failed, `0` validator errors**, and exact `gbufferContract` verified across all 5 packs (table above).
- **Runtime `v0.6.0` static audit:**
  - `clang++ -std=c++17 -Wall -Wextra -fsyntax-only MetalRTXShaders.h: OK`
  - `sizes: PP=48 Frame=368 Ext=592 Synth=64`
  - **`RUNTIME STATIC AUDIT PASSED (6 files, 0 errors)`** (`0` stale `v0.5.4`, `0` banned UI/ARC/`typeof(`/`copyFromTexture`/global-ctor tokens, balanced delimiters).

## Blockers / Limitations

- Pond OS has no local `xcrun` / `iPhoneOS.sdk`; full `arm64-apple-ios` compilation awaits pushing `main` to trigger `.github/workflows/build-runtime.yml`.
- All 5 shader packs MUST be re-converted with **`Studio v0.5.0`** (`--runtime-target v0.6`) so `gbufferContract`, `_mrtx_log`/`_mrtx_log2`/`_mrtx_acos`/`_mrtx_asin`, `reinhard_inverse` safety, and `SEUS-v11.0`'s `tone_gain_normalized` are present.

## Next Step

1. Review local commit on `main`, then run `git push origin main` to trigger `.github/workflows/build-runtime.yml` (`build-runtime` builds `MetalRTX.dylib` **`v0.6.0`**, `verify-studio-tests` runs `18/18` tests on `ubuntu-latest`).
2. Re-convert all 5 packs with **`Studio v0.5.0`**, inject `build/MetalRTX-v0.6.0.ipa`, transfer via **LocalSend → LiveContainer**, test on iPad A16, and inspect `Documents/metalrtx_session_log.txt` (`[DEPTH_PROBE]`, `[UNIFORMS_FULL]`, per-MRT `[PROBE]`, and `[POST_COPY]`).
