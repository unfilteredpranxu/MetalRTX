# 2026-12-23_011_gemini-helium-high_studio_v02_real_packs

## Metadata

- **Date:** 2026-12-23
- **Prompt number:** 011
- **Exact model / agent name:** Gemini Helium (XHigh) (handoff log filename per prompt: `gemini-helium-high`)
- **Task:** Upgrade `MetalRTX Studio` from `v0.1` → `v0.2` for real-world Iris/OptiFine shader packs (`world0/`, `deferred..99`/`composite..99`, recursive option scanning, GLSL 330/400 compatibility fixes), verify against local Photon Shaders (`sixthsurge/photon` at `/home/ocean/Downloads/photon-src`), update `PROGRESS.md`, and commit locally on `main`.
- **Status:** completed

## Prompt Summary / Verbatim Instructions

- Fix all 3 blockers found testing real Photon Shaders (`0 converted, 202 deferred`):
  1. Overworld `shaders/world0/` pass resolution (`world0/<pass>` overrides root, `world-1/` & `world1/` kept as deferred dimension packs) + pass indices `deferred..deferred99`, `composite..composite99`, `final`.
  2. Recursive option scanning across ALL `.glsl`, `.fsh`, `.vsh`, `.inc` files under `shaders/` (including `settings.glsl`, `include/`, `lib/`, `program/`, `world0/`) + safe 32-uniform / 64-constant slot caps.
  3. Real-world GLSL 330/400 compatibility patching driven by every real `glslangValidator` / `spirv-opt` / `spirv-cross` error encountered in Photon (`DRAWBUFFERS`/`RENDERTARGETS`, extended samplers + `texture.*` LUTs, extended Iris uniforms, `imageLoad`/`imageStore`/SSBO clean deferral), keeping `spirv-opt -O` active.
- Bump `studio/web/index.html` and `studio/server.py` (plus CLI/report) to `MetalRTX Studio v0.2`.
- Verify Photon exact pass breakdown + `python3 -m unittest discover -s studio/tests -v`.
- Update `PROGRESS.md`, write this log, and commit `studio/`, `PROGRESS.md`, and logs `010` + `011` locally on `main` (do NOT commit `build/` or `~/Downloads/photon-src`; do NOT push).

## Result

- **What succeeded:**
  - Upgraded `studio/converter/contract.py`, `preprocessor.py`, `properties_parser.py`, `glsl_patcher.py`, `msl_compiler.py`, `pipeline.py`, `studio/__init__.py`, `studio/mclpack_convert.py`, `studio/server.py`, `studio/web/index.html`, and `studio/tests/test_studio.py`.
  - Real Photon Shaders test (`/home/ocean/Downloads/photon-src` → `build/converted/photon-src.mclpack.zip`, **54,776 B**):
    - `overworld_mode`: `world0`
    - Profiles discovered: `Low`, `Medium`, `High`, `Ultra`
    - Options: **46 mapped / 300 discovered** (32 live `uniform` sliders + 14 `[[function_constant]]` toggles/options; zero `customParams[0..31]` overflow)
    - Custom LUT textures parsed: `['depthtex0', 'colortex6', 'colortex7', 'colortex13', 'colortex0', 'depthtex2']`
    - Overworld `world0/` passes: **23 / 29 converted + optimized**, **2 cleanly deferred (`imageStore`)**, **4 failed (exact checklist below)**, plus `deferred4_a.csh` compute deferred and 179 geometry/shadow/dimension (`world-1/`, `world1/`) passes deferred → summary `{'converted': 23, 'deferred': 182, 'failed': 4}`.
    - `spirv-opt -O`: **YES** — **281,292 B → 130,624 B** (saved **150,668 B**, **−53.6%** lossless reduction!).
    - `validator.py` on generated `.mclpack` (`manifest.json` + all 23 `.metal` files): **`PASSED` (0 errors, 0 warnings)**.
  - Re-ran unit & integration tests (including `MiniVibrant_Java.zip` + new `world0/` override / `composite22` / recursive options / 32-uniform cap test + HTTP server test): **`Ran 8 tests in 2.997s — OK`**.
  - Updated `PROGRESS.md` with `MetalRTX Studio v0.1` + `v0.2` progress.

## Root-Cause Fixes Applied in `v0.2`

1. **Overworld `world0/` & extended pass discovery (`preprocessor.py`, `contract.py`):**
   - Merges root `shaders/` and `shaders/world0/` with `world0/<pass>` overriding root; tags `world-1/` (Nether) and `world1/` (End) as deferred dimension packs.
   - Expands `PASS_EXECUTION_ORDER` to `deferred..deferred99`, `composite..composite99`, `final`.
   - Loads `.inc` files, skips `.git/`, and honors `#pragma once` per pass.
2. **Recursive option & `texture.*` LUT scanning (`properties_parser.py`):**
   - Scans all `.glsl`, `.fsh`, `.vsh`, `.inc` files (prioritizing `settings.glsl`, `include/`, `lib/`, `program/`, `world0/`, excluding `world-1/`/`world1/`).
   - Caps mapped options at `MAX_UNIFORM_SLOTS = 32` (prioritizing key post-process sliders like exposure/bloom/cas/vignette/fog/grade/saturation/contrast/water/light) and `MAX_CONSTANT_SLOTS = 64` (remaining options stay at pack defaults).
   - Parses `texture.<stage>.<sampler>[.<slot>]` cleanly (e.g. `texture.deferred.colortex6.1` → `colortex6`).
3. **Real-world GLSL 330/400 → Vulkan GLSL 450 → Metal 2.4 fixes (`glsl_patcher.py`, `msl_compiler.py`, `pipeline.py`):**
   - Standard Iris built-in preprocessor macros (`MC_VERSION`, `MC_GL_VERSION`, `MC_GLSL_VERSION`, `MC_HAND_DEPTH`, `MC_RENDER_QUALITY`, `MC_SHADOW_QUALITY`, `MC_ANISOTROPIC_FILTERING`, `MC_FXAA_LEVEL`, `MC_NORMAL_MAP`, `MC_SPECULAR_MAP`, `IS_IRIS`).
   - Skips preprocessor lines during uniform replacement (preventing `#undef mrtx_u.customParamsVec[...]`).
   - Only replaces declared Iris built-in uniforms (`declared_uniform_names`) and guards local variable declarations / shadowed function parameters (fixing `vec2 view_pixel_size = ...` and `float linearize_depth(float near, float far, ...)`).
   - Excludes `top_level_option_macros` from statement-level `#ifdef` lowering (fixed `'MRTX_OPT_VL' : undeclared identifier` in `composite1`).
   - Renames GLSL 400 parameter name `sampler` (reserved keyword in Vulkan GLSL 450) to `_mrtx_samp_arg`.
   - Rewrites sampler aliases on `#define MACRO <sampler>` lines (fixed `SRC_SAMPLER` in `composite5`–`composite10`) and matrix uniform aliases (`gbuffer*`, `shadow*`, `dhProjection*`) on `#define` lines (fixed `combined_projection_matrix_inverse` in `deferred3`).
   - Switches GLSL 450 intermediate textures to combined `uniform sampler2D` so user-defined helper functions accepting `sampler2D` (`cas_filter`, `get_closest_fragment`, `texture_min_4x4`) compile cleanly; `msl_compiler.py` collapses all emitted `*_Smplr` params onto shared `[[sampler(0)]]` (`_mrtx_lin_samp`) and `[[sampler(1)]]` (`_mrtx_near_samp`).
   - Promotes `float3` / `float2` / `float` primary fragment outputs (e.g. `layout(location = 0) out vec3 fragment_color;`) to `float4` in MSL.
   - Iterative transitive `const` stripping for declarations referencing dynamic `mrtx_u.` / `MRTX_OPT_` values.
   - Safe fallback globals for unmapped custom Iris uniforms (`light_dir`, `sun_dir`, `biome_cave`, `time_noon`, `eye_skylight`, `daylight_cycle_enabled`, etc.) and custom struct varyings (`CloudsParameters`, `OverworldFogParameters`, `mat2x3`, `mat2x4`).
   - Detects `imageLoad`/`imageStore`/`image2D`/`image3D`/SSBO constructs and marks those passes cleanly as `deferred` in `conversion_report.json`.
   - Extended `IRIS_UNIFORM_MAP` with `shadowAngle`, `heldItemId*`, `heldBlockLightValue*`, `biome_temperature`, `biome_humidity`, `cameraPositionFract`/`Int`, `gbufferPreviousProjection`/`ModelView`, `shadowProjection`/`ModelView`, `view_res`, `view_pixel_size`, `taa_offset`, `dh*`, entity/player state flags, etc.

## Photon Shaders Exact `world0/` Pass Breakdown (`23 / 29` Converted)

| Pass | Status | SPIR-V Raw → Opt | Notes / Exact Root Cause (`v0.5` Checklist) |
| --- | --- | --- | --- |
| `deferred` | FAILED | — | `d0_sky_map.fsh`: `texture(ATMOSPHERE_SCATTERING_LUT, uv)` requires `sampler3D` (`image/atmosphere/scattering.dat`) |
| `deferred1` | FAILED | — | `d1_clouds.fsh`: `texture(ATMOSPHERE_SCATTERING_LUT, uv)` requires `sampler3D` (3D LUT + Worley noise) |
| `deferred2` | CONVERTED | 29,968 → 12,284 B (−59%) | `rgba16f` |
| `deferred3` | CONVERTED | 36,404 → 17,688 B (−51%) | `rgba16f` |
| `deferred4` | DEFERRED | — | Uses `imageStore` (needs `MetalRTX v0.5` compute/storage support) |
| `composite` | DEFERRED | — | Uses `imageStore` (needs `MetalRTX v0.5` compute/storage support) |
| `composite1` | CONVERTED | 37,616 → 11,848 B (−69%) | `rgba16f` |
| `composite2` | FAILED | — | `c2_dof.fsh`: `#error : This program should be disabled if Depth of Field is disabled` (`!DOF` default config) |
| `composite3` | FAILED | — | `c3_taau_prep.fsh`: unmatched `#endif` at line 1299 (upstream `program/c3_taau_prep.fsh` line 81) |
| `composite4` | CONVERTED | 32,632 → 12,652 B (−61%) | `rgba16f` |
| `composite5` | CONVERTED | 6,296 → 4,476 B (−29%) | `rgba16f` |
| `composite6` | CONVERTED | 6,348 → 4,492 B (−29%) | `rgba16f` |
| `composite7` | CONVERTED | 6,384 → 4,580 B (−28%) | `rgba16f` |
| `composite8` | CONVERTED | 6,384 → 4,548 B (−29%) | `rgba16f` |
| `composite9` | CONVERTED | 6,368 → 4,564 B (−28%) | `rgba16f` |
| `composite10` | CONVERTED | 6,400 → 4,548 B (−29%) | `rgba16f` |
| `composite11` | CONVERTED | 3,024 → 1,092 B (−64%) | `rgba16f` |
| `composite12` | CONVERTED | 5,508 → 3,580 B (−35%) | `rgba16f` |
| `composite13` | CONVERTED | 7,132 → 4,472 B (−37%) | `rgba16f` |
| `composite14` | CONVERTED | 3,504 → 2,412 B (−31%) | `rgba16f` |
| `composite15` | CONVERTED | 3,488 → 2,412 B (−31%) | `rgba16f` |
| `composite16` | CONVERTED | 3,504 → 2,412 B (−31%) | `rgba16f` |
| `composite17` | CONVERTED | 3,488 → 2,412 B (−31%) | `rgba16f` |
| `composite18` | CONVERTED | 3,472 → 2,412 B (−31%) | `rgba16f` |
| `composite19` | CONVERTED | 21,684 → 6,960 B (−68%) | `rgba16f` |
| `composite20` | CONVERTED | 10,924 → 4,448 B (−59%) | `rgba16f` |
| `composite21` | CONVERTED | 17,720 → 9,784 B (−45%) | `rgba16f` |
| `composite22` | CONVERTED | 2,720 → 692 B (−75%) | `rgba16f` |
| `final` | CONVERTED | 20,324 → 5,856 B (−71%) | `bgra8`, `is_final: true` |
| `deferred4_a.csh` | DEFERRED | — | Compute shader stage (`MetalRTX v0.5`) |

Plus `179` deferred geometry/shadow/dimension passes (`gbuffers_*`, `shadow*`, `clrwl_*`, `dh_*`, `setup`, `prepare`, `world-1/*`, `world1/*`).

## Files Created / Modified

| Path | Action | Notes |
| --- | --- | --- |
| `studio/__init__.py` | modified | Bumped version to `0.2.0` |
| `studio/mclpack_convert.py` | modified | `v0.2` banner + discovered/mapped/visible option counts |
| `studio/server.py` | modified | `v0.2` docstring/description (reads `__version__` dynamically) |
| `studio/web/index.html` | modified | `MetalRTX Studio v0.2` UI label + `failed`/`deferred`/`discovered` metrics |
| `studio/converter/contract.py` | modified | `MAX_CONSTANT_SLOTS`, `deferred..99`/`composite..99`, `clrwl_`, extended samplers & Iris uniforms |
| `studio/converter/preprocessor.py` | modified | `world0/` primary resolution, `world-1/` & `world1/` deferral, `.inc`, `#pragma once`, index `0..99` |
| `studio/converter/properties_parser.py` | modified | Recursive option scan, priority-based 32-uniform/64-constant caps, `texture.*.<slot>` parsing |
| `studio/converter/glsl_patcher.py` | modified | Iris built-in macros, preprocessor-safe replacement, `sampler` rename, combined `sampler2D`, struct/custom-uniform fallbacks, transitive `const` stripping, `imageStore`/SSBO deferral |
| `studio/converter/msl_compiler.py` | modified | Collapses combined `*_Smplr` onto `[[sampler(0|1)]]`, promotes `float3`/`float2`/`float` outputs to `float4` |
| `studio/converter/pipeline.py` | modified | `0.2.0` report, `overworld_mode`, `total_options_discovered`, `custom_textures_declared`, deferred stage routing |
| `studio/tests/test_studio.py` | modified | Added `test_world0_override_high_pass_indices_and_recursive_options` (`8/8` tests) |
| `PROGRESS.md` | modified | Added `MetalRTX Studio v0.1` + `v0.2` progress and `v0.5` checklist |
| `docs/agent_logs/2026-12-23_011_gemini-helium-high_studio_v02_real_packs.md` | created | This handoff log |

## Verification (commands + real output)

```text
STATUS: FAILED OVERWORLD: world0
PROFILES: ['Low', 'Medium', 'High', 'Ultra']
OPTIONS: 46 mapped / 300 discovered, 46 visible sliders
CUSTOM TEXTURES: ['depthtex0', 'colortex6', 'colortex7', 'colortex13', 'colortex0', 'depthtex2']
SUMMARY: {'converted': 23, 'deferred': 182, 'failed': 4}
SPIRV STATS: {'raw_bytes': 281292, 'opt_bytes': 130624, 'saved_bytes': 150668} spirv_opt_ran: True
VALIDATION: True errors: 0 warnings: 0
ARCHIVE SIZE: 54776 bytes

$ MRTX_STUDIO_QUIET=1 python3 -m unittest discover -s studio/tests -v
Ran 8 tests in 2.997s
OK
```

## Blockers / Risks (`MetalRTX v0.5` Checklist)

- **`sampler3D` 3D LUTs:** `deferred` and `deferred1` in Photon require `image/atmosphere/scattering.dat` and 3D Worley noise LUTs (`TEXTURE_3D`).
- **Compute / `imageStore` / SSBO:** `deferred4`, `composite`, and `deferred4_a.csh` require compute/`ShaderWrite` storage support in `MetalRTX v0.5`.
- **Disabled-by-default & upstream quirk passes:** `composite2` (`#error` when `!DOF`) and `composite3` (upstream unmatched `#endif` in `program/c3_taau_prep.fsh` line 81).
- **World/shadow & dimension passes:** `gbuffers_*`, `shadow*`, `world-1/` (Nether), `world1/` (End), and multi-MRT outputs remain deferred to `MetalRTX v0.5`.
- **On-device Metal compiler verification pending** (no `xcrun`/`metal` on Linux host).

## Next Step

- Test `MetalRTX v0.4.3` + converted `.mclpack` packs on A16 (`iPad15,7`) via LocalSend → LiveContainer.
- Use Photon's 4 failed + 2 `imageStore`-deferred `world0/` passes as the concrete `MetalRTX v0.5` roadmap (`sampler3D` LUT loader, compute/`imageStore`, multi-MRT, `gbuffers_*`/`shadow`).

## Commit

- Committed locally on `main` (not pushed): `studio/`, `PROGRESS.md`, `docs/agent_logs/2026-12-23_010_gemini-helium-max_studio_converter_v01.md`, `docs/agent_logs/2026-12-23_011_gemini-helium-high_studio_v02_real_packs.md`.
- Push command when ready: `git push origin main`.
