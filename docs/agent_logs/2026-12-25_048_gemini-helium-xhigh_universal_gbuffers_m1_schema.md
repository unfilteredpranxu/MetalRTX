# 2026-12-25_048_gemini-helium-xhigh_universal_gbuffers_m1_schema

## Metadata

- **Date:** 2026-12-25
- **Prompt number:** 048
- **Exact model / agent name:** Gemini Helium (XHigh)
- **Task:** Milestone M1 — `studio/converter/` universal schema, format preservation, pipeline directives, `universal` `depthtex0`, and `manifest.json` contract
- **Status:** completed (local commit on `universal-gbuffers`, not pushed)

## Prompt Summary / Verbatim Instructions

- High-level summary: Implement Milestone M1 on branch `universal-gbuffers` without pushing or touching `runtime/` or `shaders/raw/`.
- Key requirements:
  - Preserve real `colortex` pixel formats (`r8`, `rg8`, `rgba8`, `rgba8_snorm`, `r16f`, `rg16f`, `rgba16f`, `r32f`, `rg32f`, `rgba32f`, `rgb10_a2`, `r11f_g11f_b10f`, `bgra8`; fallback `rgba16f` only for unknown/unmapped GL formats).
  - Extend `_CONST_FORMAT_RE` for `gaux1Format`..`gaux4Format` (mapped to `colortex4..7`).
  - Parse `colortex<N>.clear` / `clearColor`, `colortex<N>.mipmap`, `flip.<pass>.colortex<N>`, `blend.<pass>`, `alphaTest.<pass>`, `depthWrite.<pass>`, `culling.<pass>`, and shadow directives (`shadowMapResolution`, `shadowDistance`, `sunPathRotation`, `shadowHardwareFiltering*`).
  - Fix `_parse_drawbuffers` across `#if` blocks for `DRAWBUFFERS` / `RENDERTARGETS`.
  - Add `runtime_target = "universal"` (`format_version: 2`, `depth2d<float>` for `depthtex0`) while keeping `"v0.8"` backward-compatible (`format_version: 1`, `texture2d<float>`).
  - Extend `manifest.json` with top-level `colortex_formats`, `colortex_clear`, `colortex_clear_colors`, `colortex_mipmaps`, `shadow`, and per-pass `stage`, `vertex_function`, `vertex_layout`, `blend`, `alpha_test`, `depth_write`, `cull`, `flip_buffers`.
  - Ensure `shaders/` is in `.gitignore`, keep `shaders/raw/` untouched, and preserve full versioned pack names + `_universal` suffix for `"universal"` default output naming.
  - Add focused unit tests in `studio/tests/`, run `python3 -m unittest discover -s studio/tests` and `git diff --check`, and commit locally on `universal-gbuffers`.
- Out of scope / explicitly forbidden:
  - Do NOT touch `runtime/`, do NOT touch `main`, do NOT `git push`, do NOT modify `shaders/raw/`.

## Result

- What succeeded:
  - Expanded `contract.py` with `UNIVERSAL_FORMAT_VERSION = 2`, `SUPPORTED_FORMAT_VERSIONS`, 13 preserved `SUPPORTED_PIXEL_FORMATS`, `"universal"` in `RUNTIME_TARGETS`, `SUPPORTED_PASS_STAGES`, `SUPPORTED_VERTEX_LAYOUTS`, and `LEGACY_COLORTEX_ALIAS_TO_NAME`.
  - Expanded `properties_parser.py` with full `_FORMAT_TO_MRTX`, `gaux[1-4]Format` + trailing-comment support in `_CONST_FORMAT_RE`, `canonicalize_colortex_name()`, and `parse_pipeline_directives()` (covering `colortex<N>.clear`, `clearColor`, `mipmap`, `flip.<pass>.colortex<N>`, `blend.<pass>[.<buf>]`, `alphaTest.<pass>`, `depthWrite.<pass>`, `culling.<pass>`, and `shadow` config where `hardware_filtering` is `{"shadowtex0": bool, "shadowtex1": bool}`).
  - Unified `#if`-aware `_parse_drawbuffers_all()` / `_parse_drawbuffers()` in `glsl_patcher.py` (skipping `//` comments and provably inactive `#if 0` / `MC_VERSION` branches, preferring longer target lists and `RENDERTARGETS` on ties); reused from `gbuffer_analyzer.py` and dropped its redundant `all_db_lists` override.
  - Enabled `"universal"` in `glsl_patcher.py` (hardware `depth2d<float>` for `depthtex0`, live EU/Shadow UBOs, MRT `MRTXFragOut`), `msl_compiler.py` (`MRTXFragOut` MRT path), `validator.py` (`SUPPORTED_FORMAT_VERSIONS`, `universal` requires `format_version == 2`, validates new top-level/per-pass keys, enforces `depth2d<float>` on `depthtex0`), `pipeline.py` (top-level + per-pass manifest fields and versioned `<pack_stem>_universal.mclpack` default naming using `in_path.name` for folders so `.3` is never truncated by `Path.stem`), and `mclpack_convert.py` (`--runtime-target universal`).
  - Kept pre-existing `shaders/` entry in `/home/ocean/MetalRTX/.gitignore`; left `shaders/raw/` untouched.
  - Added `test_m1_formats_gaux_directives_and_drawbuffers` and `test_m1_universal_target_depthtex0_and_manifest_schema` in `studio/tests/test_studio.py` and updated `WebServerTests` `runtime_targets` expectation.
- What failed or was skipped:
  - First test run caught `Path("UnivDemo_v1.2.3").stem` truncating `.3` on versioned folders; fixed in `pipeline.py` (`in_path.name[:-4]` for `.zip`, else `in_path.name`) and re-ran cleanly.
- Phase / progress updated? [x]

## Files Created / Modified

| Path | Action | Notes |
| --- | --- | --- |
| `.gitignore` | modified | Added `shaders/` (already present in working tree on `universal-gbuffers`, included in commit) |
| `studio/converter/contract.py` | modified | Added `UNIVERSAL_FORMAT_VERSION`, `SUPPORTED_FORMAT_VERSIONS`, 13 pixel formats, `"universal"` target, pass stages, vertex layouts, legacy aliases |
| `studio/converter/properties_parser.py` | modified | Full format preservation, `gaux1..4Format`, trailing comment support, `canonicalize_colortex_name`, `parse_pipeline_directives` |
| `studio/converter/glsl_patcher.py` | modified | `#if`-aware `_parse_drawbuffers_all`/`_parse_drawbuffers`, `"universal"` MRT + `depth2d<float>` `depthtex0` |
| `studio/converter/gbuffer_analyzer.py` | modified | Reused `_parse_drawbuffers_all` from `glsl_patcher.py`, dropped redundant `all_db_lists` override |
| `studio/converter/msl_compiler.py` | modified | Added `"universal"` to native `MRTXFragOut` MRT condition |
| `studio/converter/pipeline.py` | modified | Emits `format_version=2` for `"universal"`, new top-level & per-pass manifest fields, versioned `<pack_stem>_universal` default naming |
| `studio/converter/validator.py` | modified | Validates `format_version` 1/2, `universal` requires 2, validates new manifest fields |
| `studio/mclpack_convert.py` | modified | Added `"universal"` to `--runtime-target` choices |
| `studio/tests/test_studio.py` | modified | Added M1 unit & end-to-end tests; updated `runtime_targets` assertion in `WebServerTests` |
| `PROGRESS.md` | modified | Updated header, added Prompt 048 entry, updated next step to M2 |
| `docs/agent_logs/2026-12-25_048_gemini-helium-xhigh_universal_gbuffers_m1_schema.md` | created | This handoff log |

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
Ran 24 tests in 35.725s

OK

$ git diff --check
(exit 0, clean)
```

## Blockers / Risks

- `runtime/Sources/MetalRTX/MRTXPackManager.mm` does not yet consume `format_version: 2`, per-pass `stage`/`vertex_function`/`vertex_layout`/`blend`/`alpha_test`/`depth_write`/`cull`/`flip_buffers`, or real non-`RGBA16Float` `colortex_formats` (intentionally deferred to M4 per milestone plan).
- `colortex_clear` intentionally remains a flat `{colortexN: bool}` map matching existing `MRTXPackManager.mm:2011`; `colortex_clear_colors` is emitted as a sibling dict `{colortexN: [r, g, b, a]}`.
- Note: `studio/` edits were committed on branch `universal-gbuffers` in `/home/ocean/MetalRTX` (where `universal-gbuffers` is checked out and `shaders/raw/` resides).

## Next Step

- **Prompt 049 (Milestone M2):** Extend `studio/converter/` with `.vsh`+`.fsh` pairing & OptiFine fallback inheritance for `shadow` and `gbuffers_*`, `patch_vertex_pass` + varying linker + `-S vert` in `msl_compiler.py`, and non-fullscreen `validator.py` support.

## Commit

- Commit message: `feat(studio): implement universal pipeline schema, directives, and formats (M1)`
- Push status: not pushed
