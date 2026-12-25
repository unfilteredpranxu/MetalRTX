# 2026-12-25_049_gemini-helium-xhigh_universal_gbuffers_m2_geometry_compiler

## Metadata

- **Date:** 2026-12-25
- **Prompt number:** 049
- **Exact model / agent name:** Gemini Helium (XHigh)
- **Task:** Milestone M2 — Iris-first + OptiFine legacy geometry compiler (`preprocessor.py`, `glsl_patcher.py`, `msl_compiler.py`, `auto_repair.py`, `validator.py`, `pipeline.py`)
- **Status:** completed (local commit on `universal-gbuffers`, not pushed)

## Prompt Summary / Verbatim Instructions

- High-level summary: Implement Milestone M2 on branch `universal-gbuffers` (Iris-first `#define IS_IRIS 1` + full legacy OptiFine GLSL 120 aliases) without pushing or touching `runtime/`.
- Key requirements:
  - Stage discovery & Iris fallback chain for `shadow*`, `gbuffers_*`, `deferred*`, `composite*`, `final` in `"universal"` mode (keep `"v0.8"` 100% unchanged); emit `source_program` in `manifest.json`.
  - `patch_vertex_pass` in `glsl_patcher.py` bridging modern Iris + legacy OptiFine inputs onto Bedrock 26.70 `RenderChunk` (`attr[0..3]`, `buffer(0)` `_Global`, vertex UBOs at `buffer(2/3/4)`), decoding `a_texcoord0` bit-15 flag and `a_texcoord1` `0..15`/`0..240` lightmap UV, passing `_mrtx_v_viewPos`/`_mrtx_v_uv0`/`_mrtx_v_lmUV`, and remapping GL `[-1,1]` Z → Metal `[0,1]` Z without double-converting pure `ftransform()`.
  - Varying interface linker matching `.vsh` `out`/`varying` (incl. `gl_FrontColor`, `gl_TexCoord[i]`, `gl_FogFragCoord`) to `.fsh` `in`/`varying` with matching `layout(location = N)` & qualifiers, plus safe `const` defaults for `.fsh`-only inputs; geometry `.fsh` locks `texture(0)=lightmap`, `texture(1)=gtexture` (`normals`/`specular` at `2`/`3`), `dFdx`/`dFdy` normal & tangent reconstruction, and `discard`.
  - `-S vert` + `-S frag` compilation in `msl_compiler.py`, auto-repair guard refusing zero-injection for protected geometry symbols in `auto_repair.py`, and geometry pair checks in `validator.py`.
  - Unit tests compiling both a modern Iris pack and a legacy OptiFine pack via real `glslangValidator` + `spirv-opt` + `spirv-cross`, plus GL→Metal Z numeric check; run `unittest` + `git diff --check` and commit locally on `universal-gbuffers`.
- Out of scope / explicitly forbidden:
  - Do NOT touch `runtime/`, do NOT touch `main`, do NOT `git push`, do NOT modify `shaders/raw/`.

## Result

- What succeeded:
  - Added geometry pass lists, `IRIS_PROGRAM_FALLBACKS`, vertex/texture slot constants, `PROTECTED_GEOMETRY_BUILTINS`, and `MRTX_RENDERCHUNK_VGLOBAL_{GLSL,MSL}` in `contract.py`.
  - Added `_resolve_program_with_fallback()` and `include_geometry=False` default parameter on `load_pack_contents()` in `preprocessor.py` (emitting `source_program` on `DiscoveredPass`).
  - Added `LinkedVarying`, `VaryingLinkResult`, `VertexPatchResult`, `link_varying_interface()`, and `patch_vertex_pass()` in `glsl_patcher.py`, extended `patch_fragment_pass()` with `pass_stage` and `varying_link`, and added `(?!\s*\()` in `_replace_sampler_map()` so `uniform sampler2D texture;` never corrupts GLSL 450 `texture(...)` calls.
  - Added `compile_geometry_pair_to_msl()` (`-S vert` + `-S frag` into combined `shaders/<pass>.metal`) in `msl_compiler.py`, keeping vertex buffers at `[[buffer(0/2/3/4)]]` and fragment buffers at `[[buffer(0/1/2)]]`.
  - Added `is_geometry` guard in `auto_repair.py` refusing to zero-inject `PROTECTED_GEOMETRY_BUILTINS`.
  - Updated `validator.py` to validate geometry vertex+fragment pairs, `MRTXRenderChunkVGlobal` @ `[[buffer(0)]]`, zero `[[buffer(1)]]` collision, and matching `[[user(locnN)]]` types.
  - Wired `"universal"` geometry pass compilation into `pipeline.py` (recording `source_program`, `vertex_function`, `vertex_layout`, `stage`, `inputs`, `output_targets`).
  - Caught & fixed 2 real issues during testing: restored `_DEPTH_SAMPLERS` / `_XYZW` lines removed during edit in `glsl_patcher.py`, and fixed `_strip_color_attrs_from_struct` mutating `code` before slicing `head` with `m.start()` in `msl_compiler.py` (which had left truncated `fragment ... main0(` on MRT geometry passes).
  - Added 3 M2 tests in `studio/tests/test_studio.py` (`test_m2_modern_iris_geometry_pack_universal`, `test_m2_legacy_optifine_geometry_pack_universal`, `test_m2_auto_repair_refuses_protected_geometry_builtins_and_z_math`).
- What failed or was skipped:
  - Nothing failed on final verification; real-pack M3 sweep (`MakeUp-UltraFast`, `BSL`, `Complementary`, `SEUS-Renewed`) is the next milestone.
- Phase / progress updated? [x]

## Files Created / Modified

| Path | Action | Notes |
| --- | --- | --- |
| `studio/converter/contract.py` | modified | Geometry pass lists, Iris fallbacks, non-colliding vertex/texture slots, protected builtins, `MRTX_RENDERCHUNK_VGLOBAL_{GLSL,MSL}` |
| `studio/converter/preprocessor.py` | modified | `include_geometry` flag, Iris fallback resolution, `source_program` tracking |
| `studio/converter/auto_repair.py` | modified | Refuses zero-injection for `PROTECTED_GEOMETRY_BUILTINS` when `is_geometry=True` |
| `studio/converter/glsl_patcher.py` | modified | `link_varying_interface`, `patch_vertex_pass`, geometry mode in `patch_fragment_pass`, `texture(...)` call guard, `dFdx`/`dFdy` normal & tangent helpers |
| `studio/converter/msl_compiler.py` | modified | `compile_geometry_pair_to_msl` (`-S vert` + `-S frag`), unique per-pass structs, fixed MRT `head` strip offset bug |
| `studio/converter/validator.py` | modified | Validates geometry entry points, vertex `buffer(0)` / no `buffer(1)` collision, and matching `[[user(locnN)]]` types |
| `studio/converter/pipeline.py` | modified | Compiles geometry pairs in `"universal"` mode and emits `source_program` & `vertex_function` |
| `studio/tests/test_studio.py` | modified | Added modern Iris, legacy OptiFine, auto-repair guard, and GL→Metal Z numeric tests |
| `PROGRESS.md` | modified | Updated header, added Prompt 049 entry, updated next step to M3 |
| `docs/agent_logs/2026-12-25_049_gemini-helium-xhigh_universal_gbuffers_m2_geometry_compiler.md` | created | This handoff log |

## Verification (commands + real output)

```text
$ cd /home/ocean/MetalRTX && python3 -m unittest discover -s studio/tests -v
test_all_five_shader_families_and_device_targets (test_studio.EndToEndConversionTests.test_all_five_shader_families_and_device_targets) ... ok
test_auto_repair_loop_and_lut_metadata (test_studio.EndToEndConversionTests.test_auto_repair_loop_and_lut_metadata) ... ok
test_cli_invocation (test_studio.EndToEndConversionTests.test_cli_invocation) ... ok
test_convert_minivibrant_end_to_end (test_studio.EndToEndConversionTests.test_convert_minivibrant_end_to_end) ... ok
test_depth_helper_nested_parens_in_msl (test_studio.EndToEndConversionTests.test_depth_helper_nested_parens_in_msl) ... ok
test_exposure_varying_default_and_validator_rejects_black_final (test_studio.EndToEndConversionTests.test_exposure_varying_default_and_validator_rejects_black_final) ... ok
test_fragcoord_multiout_sampler_helper_and_skipped_profile_pass (test_studio.EndToEndConversionTests.test_fragcoord_multiout_sampler_helper_and_skipped_profile_pass) ... ok
test_m1_formats_gaux_directives_and_drawbuffers (test_studio.EndToEndConversionTests.test_m1_formats_gaux_directives_and_drawbuffers) ... ok
test_m1_universal_target_depthtex0_and_manifest_schema (test_studio.EndToEndConversionTests.test_m1_universal_target_depthtex0_and_manifest_schema) ... ok
test_m2_auto_repair_refuses_protected_geometry_builtins_and_z_math (test_studio.EndToEndConversionTests.test_m2_auto_repair_refuses_protected_geometry_builtins_and_z_math) ... ok
test_m2_legacy_optifine_geometry_pack_universal (test_studio.EndToEndConversionTests.test_m2_legacy_optifine_geometry_pack_universal) ... ok
test_m2_modern_iris_geometry_pack_universal (test_studio.EndToEndConversionTests.test_m2_modern_iris_geometry_pack_universal) ... ok
test_safe_math_wrappers_and_finite_return_sanitizer (test_studio.EndToEndConversionTests.test_safe_math_wrappers_and_finite_return_sanitizer) ... ok
test_texcoord_rewrite_validator_vec4_and_lut_bundling (test_studio.EndToEndConversionTests.test_texcoord_rewrite_validator_vec4_and_lut_bundling) ... ok
test_universal_sampler_binding_and_zero_unbound_samplers (test_studio.EndToEndConversionTests.test_universal_sampler_binding_and_zero_unbound_samplers) ... ok
test_v050_gbuffer_contract_safe_math_and_reinhard_gain (test_studio.EndToEndConversionTests.test_v050_gbuffer_contract_safe_math_and_reinhard_gain) ... ok
test_v051_fastmath_proof_bitmask_fp16_mrt_sanitizer (test_studio.EndToEndConversionTests.test_v051_fastmath_proof_bitmask_fp16_mrt_sanitizer) ... ok
test_v052_comp_af_error_inicecaves_and_seus_matid_tolerance (test_studio.EndToEndConversionTests.test_v052_comp_af_error_inicecaves_and_seus_matid_tolerance) ... ok
test_v053_seus_sun_dir_comp_bloom_clamp_and_photon_vl_fallback (test_studio.EndToEndConversionTests.test_v053_seus_sun_dir_comp_bloom_clamp_and_photon_vl_fallback) ... ok
test_v060_live_ubos_vsh_lift_shadow2d_gdepthtex_and_seus_spheremap (test_studio.EndToEndConversionTests.test_v060_live_ubos_vsh_lift_shadow2d_gdepthtex_and_seus_spheremap) ... ok
test_validator_catches_bad_msl_and_leftovers (test_studio.EndToEndConversionTests.test_validator_catches_bad_msl_and_leftovers) ... ok
test_validator_catches_position_undeclared_out_and_directives (test_studio.EndToEndConversionTests.test_validator_catches_position_undeclared_out_and_directives) ... ok
test_world0_override_high_pass_indices_and_recursive_options (test_studio.EndToEndConversionTests.test_world0_override_high_pass_indices_and_recursive_options) ... ok
test_include_expansion_and_cycle_detection (test_studio.PreprocessorAndPropertiesTests.test_include_expansion_and_cycle_detection) ... ok
test_nested_zip_discovery_and_pass_order (test_studio.PreprocessorAndPropertiesTests.test_nested_zip_discovery_and_pass_order) ... ok
test_profile_inheritance_and_lang_labels (test_studio.PreprocessorAndPropertiesTests.test_profile_inheritance_and_lang_labels) ... ok
test_get_index_and_post_convert_and_download (test_studio.WebServerTests.test_get_index_and_post_convert_and_download) ... ok

----------------------------------------------------------------------
Ran 27 tests in 55.167s

OK

$ git diff --check
(exit 0, clean)
```

## Blockers / Risks

- Non-`renderchunk` vertex layouts (`actor`, `sky`) still emit the `RenderChunk` attribute layout in `patch_vertex_pass` for now (runtime M6 will add dedicated 5-attr Actor and 3-attr Sky layouts once `gbuffers_entities`/`gbuffers_skybasic` replay lands).
- Host Linux environment lacks `xcrun metal`, so Apple Metal MSL compilation will be checked on macOS CI / iPad once M3 real-pack sweep completes and M4/M5 runtime lands.

## Next Step

- **Prompt 050 (Milestone M3):** Run `convert_pack(..., runtime_target="universal")` on `MakeUp-UltraFast-9.6b.zip` → `BSL_v10.1.10.zip` → `ComplementaryReimagined_r5.10.1 (1).zip` → `SEUS-Renewed-v1.0.1 (1).zip` from `shaders/raw/` into `shaders/prepared/` and resolve any real-pack compiler/validator issues cleanly.

## Commit

- Commit message: `feat(studio): implement Iris-first geometry vertex+fragment compiler and varying linker (M2)`
- Push status: not pushed
