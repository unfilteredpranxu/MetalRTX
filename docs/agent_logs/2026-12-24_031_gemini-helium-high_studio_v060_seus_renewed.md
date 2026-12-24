# Agent Log 031 — MetalRTX Studio v0.6.0: Real GLSL→SPIR-V→MSL v0.8 Pipeline & SEUS-Renewed Fix

- **Date:** 2026-12-24
- **Model:** Gemini Helium (High)
- **Branch / Worktree:** `upgrade_metalrtx_studio` (branched from `b5b55d8`)
- **Runtime modified?** **NO** (`git diff runtime/` = `0` bytes)

## Prompt Summary

Upgrade MetalRTX Studio to **v0.6.0** (`studio/` ONLY — do NOT touch `runtime/`) to fix `SEUS-Renewed-v1.0.1` conversion for live `MetalRTX.dylib v0.8.0` (`b5b55d8`) on iPad A16, using the real compiler pipeline (`preprocess -> glslangValidator -V -> spirv-opt -O -> spirv-cross --msl --msl-version 20400`), wiring live `[[buffer(1)]] MRTXExtendedUniforms` (`592 B`) and `[[buffer(2)]] MRTXShadowUniforms` (`256 B`), verifying ABI with `clang++ -std=c++17 -Wall -Wextra -Werror`, reconverting `SEUS-Renewed-v1_0_1.mclpack.zip`, passing all unit tests, updating `PROGRESS.md`, and committing locally (no push).

## Toolchain Verified on Pond OS

- `/usr/bin/glslangValidator` (`11:16.7.0`, GLSL 4.60, SPIR-V 1.6)
- `/usr/bin/spirv-cross` (`vulkan-sdk-1.4.370.0`)
- `/usr/bin/spirv-opt` (`SPIRV-Tools v2026.5`)
- `/usr/bin/clang++` (`23.1.7`)
- `/usr/bin/python3` (`3.14.10`)
- `pcpp` (`/home/ocean/.local/lib/python3.14/site-packages/pcpp/__init__.py`)

## Root-Cause Report (Why Studio v0.5.3 `SEUS-Renewed-v1.0.1` Failed on iPad v0.8.0)

`studio/` already ran `glslangValidator` + `spirv-opt` + `spirv-cross`; the failures came from 6 concrete GLSL 450 shim / contract bugs:

1. **Missing `[[buffer(1)]] MRTXExtendedUniforms` (592 B) & `[[buffer(2)]] MRTXShadowUniforms` (256 B):** `MetalRTX.mm` v0.8.0 binds `fu` at `[[buffer(0)]]`, `eu` at `[[buffer(1)]]`, and `shu` at `[[buffer(2)]]`, but Studio v0.5.3 only declared `[[buffer(0)]]` and fell back to `mat4(1.0)` for `gbufferModelView`, `gbufferModelViewInverse`, `shadowModelView`, `shadowModelViewInverse`, `shadowProjection`, and `shadowProjectionInverse` plus static constants for `sunAngle`/`worldTime`/`rainStrength`/`eyeBrightnessSmooth`.
2. **Ignored `.vsh` varyings zeroed SEUS lighting (`composite2 o1:C6` -> `0.0112`):** `composite2.vsh` computes `skySHR`/`skySHG`/`skySHB` (Spherical Harmonics sky irradiance), `worldSunVector`, `worldLightVector`, `sunVector`, `lightVector`, `upVector`, `timeNoon`/`timeSunriseSunset`/`timeMidnight`, `colorSunlight`, `colorSkylight`, `colorTorchlight`, `contextualFogFactor`, and `heldLightBlacklist`; `final.vsh` computes `avgSkyBrightness`. Studio v0.5.3 initialized `skySHR/G/B` to `vec4(0,0,0,1)` and `timeNoon` to `0.0`. After `composite2.fsh` line 2008 (`finalComposite *= 0.0001; LinearToGamma(finalComposite)`), `C6` collapsed to `(0.0112, 0.0138, 0.0133)`.
3. **`gdepthtex` missing from `BUFFER_ALIASES` / `ALL_KNOWN_SAMPLERS`:** Studio v0.5.3 treated `gdepthtex` as an unknown custom sampler and auto-bound it to `colortex0` (unlit albedo!) instead of `depthtex0` across `composite2`, `composite3`, `composite5`, `composite6`, and `final`.
4. **`shadow2D` dropped depth comparison `refZ` + custom shadow distortion mismatch:** `MetalRTX.mm` binds `shadow`/`shadowtex0`/`shadowtex1` as `R32Float` `texture2d<float>` (`MRTX_VVShadowCascade0_R32F`), not `depth2d<float>`. Lowering `shadow2D(shadow, vec3(uv, refZ))` to `texture(shadow, uv)` discarded `refZ` completely. Additionally, SEUS-Renewed's `worldposition.xy *= 0.95 / distortFactor` and `worldposition.z = mix(worldposition.z, 0.5, 0.8)` assume SEUS's custom `shadow.vsh`, whereas Bedrock's `DirLight@0x160` shadow map is undistorted linear ortho depth `[0, 1]`.
5. **`noisetex` sampled under `ClampToEdge` (`composite o0:C4` -> `(0, 0, 0.5, 0.5)`):** `MetalRTX.mm`'s `linearSampler` uses `MTLSamplerAddressModeClampToEdge`. `composite.fsh`'s `GetWaves()`/`textureSmooth()` sample `noisetex` outside `[0, 1]`, flattening wave gradients to `(0, 0, 1)` → `EncodeNormal(0,0,1) = (0.5, 0.5)`. (Prior to `composite`, `gaux1.xy` is cleared to `(0, 0)`.)
6. **Wrong `normalEncoding` in `gbufferContract` + `depthtex0` VV texture type:** `gbuffer_analyzer.py` emitted `"octahedral"` instead of `"seus_spheremap"` for SEUS-Renewed, and in VV mode `MetalRTX.mm` binds `depthtex0` to `MRTX_VVPostWaterDepth_R32F` (`texture2d<float>`), not `depth2d<float>`.

## Files Changed (`studio/` ONLY)

- `studio/__init__.py` — bumped `__version__` to `"0.6.0"`.
- `studio/converter/contract.py` — added `EXTENDED_UNIFORMS_SIZE=592`, `SHADOW_UNIFORMS_SIZE=256`, `EXTENDED_UNIFORMS_STRUCT_FIELDS`, `SHADOW_UNIFORMS_STRUCT_FIELDS`, `MRTX_EXTENDED_UNIFORMS_{GLSL,MSL}`, `MRTX_SHADOW_UNIFORMS_{GLSL,MSL}`, `IRIS_UNIFORM_MAP_V08`, `SHADOW_TRIGGER_{UNIFORMS,SAMPLERS}`, `RUNTIME_TARGETS = ("v0.8", "v0.6", "v0.5", "v0.4")`, `DEFAULT_RUNTIME_TARGET = "v0.8"`, missing aliases (`gdepthtex`/`depthtex` → `depthtex0`, `shadowtex` → `shadowtex0`), and tightened `FORBIDDEN_GLSL_LEFTOVERS`.
- `studio/converter/vsh_lifter.py` (NEW) — lifts matching `.vsh` `main()` varying computations into `void _mrtx_eval_vsh_varyings()` (Allman-style brace matching, arity-aware helper deduplication with `_mrtx_vsh_` prefix, compound `texcoord` assignment stripping, `3×4` SH hemisphere optimization for pure-uniform `composite2`/`composite3` loops).
- `studio/converter/glsl_patcher.py` — wired `IRIS_UNIFORM_MAP_V08` (`mrtx_eu`/`mrtx_shu`), explicit `[[buffer(1)]]`/`[[buffer(2)]]` emission, `.vsh` varying lift integration (making lifted varyings mutable globals), `_mrtx_shadow2D` software depth-compare helper (`coord.z <= d`), `fract()` repeat wrapping for `noisetex`, `vv_shadow_linear_ortho` bypass for SEUS custom shadow distortion/Z-compression, and `depthtex0` as `texture2d<float>` on `runtime_target == "v0.8"` (`depth2d<float>` preserved on `v0.4`–`v0.6`).
- `studio/converter/msl_compiler.py` — preserved distinct `[[buffer(0)]]`, `[[buffer(1)]]`, and `[[buffer(2)]]` bindings and struct definitions (`MRTXFrameUniforms`, `MRTXExtendedUniforms`, `MRTXShadowUniforms`); bumped generated header version to `v0.6.0`.
- `studio/converter/gbuffer_analyzer.py` — detects SEUS spheremap (`normal.z * 8.0 + 8.0` / `enc * 4.0 - 2.0`) as `"seus_spheremap"` instead of `"octahedral"`.
- `studio/converter/validator.py` — validates `MRTXExtendedUniforms` and `MRTXShadowUniforms` struct layouts, requires `[[buffer(2)]]` for `v0.8+` shadow-sampling passes, validates `depthtex0` as `texture2d<float>` under `v0.8`, and rejects `return float4(0)` stubs in `composite*`/`final`.
- `studio/converter/pipeline.py`, `studio/converter/preprocessor.py`, `studio/mclpack_convert.py`, `studio/server.py`, `studio/web/index.html` — bumped to `0.6.0`, passed `.vsh` source & pack files into `patch_fragment_pass`, logged `uses_extended_uniforms`, `uses_shadow_uniforms`, `vsh_varyings_lifted` in `conversion_report.json`.
- `studio/tests/test_studio.py` — updated version/v0.8 assertions and added `test_v060_live_ubos_vsh_lift_shadow2d_gdepthtex_and_seus_spheremap`.

## Verification Output

1. **SEUS-Renewed-v1.0.1 conversion (`--runtime-target v0.8 --zip`):**
   - `build/converted/SEUS-Renewed-v1_0_1.mclpack` & `build/converted/SEUS-Renewed-v1_0_1.mclpack.zip`
   - `Passes: 8 converted (0 auto-repaired, 4 MRT), 0 skipped by profile, 0 compute deferred, 0 deferred v0.6, 55 deferred to v0.5, 0 failed`
   - `spirv-opt: YES (363064 B -> 249368 B, saved 113696 B)`
   - `gbufferContract.normalEncoding`: `"seus_spheremap"`, `luts`: `3/3` bundled.
   - `composite`: `buffers=[0, 1, 2]`, `inputs=['colortex1', 'colortex2', 'colortex3', 'colortex4', 'depthtex1', 'noisetex', 'shadowtex1', 'shadowcolor0', 'shadowcolor1']`, 6 lifted `.vsh` varyings, `noisetex_repeat_wrap`.
   - `composite2`: `buffers=[0, 1, 2]`, `inputs=['colortex0', 'colortex1', 'colortex2', 'colortex3', 'colortex4_composite1', 'colortex5', 'colortex6_composite', 'depthtex0', 'depthtex1', 'noisetex', 'shadowtex0', 'shadowtex1', 'shadowcolor0', 'shadowcolor1']`, **0 unused textures**, `texture2d<float> _mrtx_tex_depthtex0 [[texture(7)]]`, 16 lifted `.vsh` varyings (including `skySHR`/`skySHG`/`skySHB`), `shadow2d_sw_compare`, `vv_shadow_linear_ortho`, `noisetex_repeat_wrap`, `sh_loop_3x4`, `matid_float_tolerance`.
2. **Generated `.metal` audit across all 8 files in `SEUS-Renewed-v1_0_1.mclpack.zip`:**
   - `Total bad files: 0` (zero leftover `texture2D(`, `shadow2D(`, `gl_FragData`, `gl_FragColor`, `gl_TexCoord`, `varying`, `attribute`, `vec2/3/4`, `mat2/3/4`, `customParamsVec`, or `return float4(0)` stubs).
3. **Host C++17 ABI check (`clang++ -std=c++17 -Wall -Wextra -Werror` vs `runtime/Sources/MetalRTX/MetalRTXShaders.h`):**
   - `ABI CHECK PASSED: 107 static_asserts verified against MetalRTXShaders.h` (`MRTXFrameUniforms=368`, `MRTXExtendedUniforms=592`, `MRTXShadowUniforms=256` and every field `offsetof` + `sizeof`).
4. **Unit & integration tests:**
   - `python3 -m unittest discover -s studio/tests -v` → **`Ran 22 tests in 25.133s — OK`**.
5. **Runtime immutability:**
   - `git diff runtime/` → `0` bytes.

## Blockers / Next Step

- Pond OS has no local iOS device test runner. Transfer `build/converted/SEUS-Renewed-v1_0_1.mclpack.zip` via **LocalSend → LiveContainer** onto iPad A16 running `MetalRTX.dylib v0.8.0` and verify:
  1. `PASS 5 composite o0:C4` wave normals are no longer flat `(0, 0, 0.5, 0.5)` (`noisetex_repeat_wrap` active).
  2. `PASS 9 composite2 o1:C6` has proper bright sunlit + SH skylight values (no longer collapsing to `0.0112`).
  3. Live `2048×2048` shadows project correctly via `[[buffer(2)]] MRTXShadowUniforms` + `shadowtex0`/`shadowtex1` software depth comparison (`vvShadows=1`).
  4. `depthtex0` binds cleanly as `texture2d<float>` matching `MRTX_VVPostWaterDepth_R32F`.
