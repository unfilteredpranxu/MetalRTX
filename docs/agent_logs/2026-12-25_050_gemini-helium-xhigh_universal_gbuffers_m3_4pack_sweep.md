# 2026-12-25_050_gemini-helium-xhigh_universal_gbuffers_m3_4pack_sweep

## Metadata

- **Date:** 2026-12-25
- **Prompt number:** 050
- **Exact model / agent name:** Gemini Helium (XHigh)
- **Task:** Milestone M3 — Offline 4-pack real-shader universal conversion sweep (`MakeUp-UltraFast-9.6b`, `BSL_v10.1.10`, `ComplementaryReimagined_r5.10.1`, `SEUS-Renewed-v1.0.1`)
- **Status:** completed (local commit on `universal-gbuffers`, not pushed)

## Prompt Summary / Verbatim Instructions

- Run `studio/mclpack_convert.py` / `convert_pack(..., runtime_target="universal")` offline against all 4 real Java packs in `shaders/raw/` in bring-up order into `shaders/prepared/`:
  1. `MakeUp-UltraFast-9.6b.zip` → `MakeUp-UltraFast-9.6b_universal.mclpack`
  2. `BSL_v10.1.10.zip` → `BSL_v10.1.10_universal.mclpack`
  3. `ComplementaryReimagined_r5.10.1 (1).zip` → `ComplementaryReimagined_r5.10.1_universal.mclpack`
  4. `SEUS-Renewed-v1.0.1 (1).zip` → `SEUS-Renewed-v1.0.1_universal.mclpack`
- Strict rules: zero pack-specific hacks, strip browser duplicate suffixes (` (1)`) while preserving dotted versions, verify `validator.py` + `FORBIDDEN_GLSL_LEFTOVERS` + `depthtex0` as `depth2d<float>` + non-colliding vertex buffers (`0/2/3/4`, no `1`), add synthetic regression tests in `studio/tests/test_studio.py`, run `unittest` + `git diff --check`, verify zero files under `shaders/` or `runtime/`, commit locally on `universal-gbuffers` (do NOT push).

## Result

- What succeeded:
  - All 4 real Java shader packs converted and passed `validator.py` with `failed=0`, `deferred_v06=0`, zero `FORBIDDEN_GLSL_LEFTOVERS`, `depthtex0` bound exclusively as `depth2d<float>`, and zero vertex `[[buffer(1)]]` collisions:
    - `MakeUp-UltraFast-9.6b_universal`: **PASSED**, `val=True (e=0)`, `17/17` converted (`auto_repaired=0`, `mrt_passes=9`).
    - `BSL_v10.1.10_universal`: **PASSED**, `val=True (e=0)`, `22/22` converted (`auto_repaired=1`, `mrt_passes=6`, `deferred_v05_compute=3` `.csh`).
    - `ComplementaryReimagined_r5.10.1_universal`: **PASSED**, `val=True (e=0)`, `20/20` converted (`auto_repaired=11`, `mrt_passes=12`, `deferred_v05_compute=3` `.csh`).
    - `SEUS-Renewed-v1.0.1_universal`: **PASSED**, `val=True (e=0)`, `20/20` converted (`auto_repaired=0`, `mrt_passes=16`).
  - Generic fixes applied (zero pack-name branches):
    - `pipeline.py`: strip trailing ` (N)` browser duplicate suffixes in `sanitize_pack_id()`; classify active `glslang` compute/storage errors as `deferred_v05_compute` via `_is_active_compute_error()`.
    - `properties_parser.py`: skip `canon_buf is None` (prevents out-of-range Voxy `colortex16`/`18`/`19` entries from leaking into `colortex_formats`).
    - `glsl_patcher.py`: `_varying_location_slots()` (`mat2`/`mat3`/`mat4` location stride); `_rewrite_macro_rhs_symbols()`; `_neutralize_ubo_field_macros()` (prevents object-like `#define <field> ...` from corrupting `mrtx_{u,eu,shu}.<field>`); refined `_find_decl_bearing_option_macros()` (tracks `brace_d` on all non-preprocessor lines and flags `#ifdef` only when declaring globals or locals referenced after `#endif`, fixing `MiniVibrant`'s `[[function_constant(0)]]` regression); `#if`-RHS option retention; strip all top-level vertex `attribute`/`in` declarations with typed defaults (excluding linked varying names to prevent `#ifdef VERTEX_SHADER` / `#ifdef FRAGMENT_SHADER` redefinition); rename all `void main()` definitions; call `_rewrite_compat_samplers()` / `_rename_reserved_sampler_params()` and bridge vertex `uniform sampler2D` declarations (with `fract()` repeat wrap on `noisetex` and optional `_mrtx_shadow2D` helper); defer compute/storage rejection to `glslang` in `"universal"` mode; map legacy/Iris matrices in geometry fragment passes; bind `.vsh` samplers propagated via `vsh_lifter.py`.
    - `vsh_lifter.py`: collect `extra_samplers` referenced by lifted `.vsh` varyings (fixes MakeUp `composite` `gaux3` → `colortex6`).
    - `msl_compiler.py`: normalize vertex texture/sampler slots (`[[texture(N)]]`, `[[sampler(0/1)]]`) and support `fragment void main0()` geometry passes.
    - `validator.py`: require `MRTXExtendedUniforms` / `MRTXShadowUniforms` only when `MRTXExtendedUniforms&` / `MRTXShadowUniforms&` is referenced (fixes vertex `[[buffer(2)]]` `MRTXFrameUniforms` false positives on BSL).
  - Added 3 synthetic regression unit tests in `studio/tests/test_studio.py`.
- What failed or was skipped:
  - Only genuinely unsupported compute/dimension `.csh` passes (`shadowcomp.csh`, `world-1/shadowcomp`, `world1/shadowcomp`) on BSL and Complementary were classified `deferred_v05_compute`.
  - No `runtime/` files modified (`git diff 22e21ff -- runtime/` = 0 lines).
  - Note: pre-existing `auto_repaired` entries on BSL (1: `MC_RENDER_STAGE_STARS`) and Complementary (11: duplicate `inIceCaves` declaration + `MC_RENDER_STAGE_{STARS,SUN,MOON}`, plus `binormal`/`tangent` in `gbuffers_water`) are benign.
- Phase / progress updated? [x]

## Files Created / Modified

| Path | Action | Notes |
| --- | --- | --- |
| `studio/converter/glsl_patcher.py` | modified | Matrix varying slots, macro RHS rewriting, UBO field macro neutralization, refined decl-bearing `#ifdef` retention, vertex attr/sampler bridging, multi-`main()` rename, fragment geometry matrices, `vsh_lifter` sampler registration |
| `studio/converter/msl_compiler.py` | modified | Vertex texture/sampler slot normalization and `fragment void main0()` geometry support |
| `studio/converter/pipeline.py` | modified | Duplicate suffix stripping, active compute error classification, `vertex_inputs` manifest key |
| `studio/converter/properties_parser.py` | modified | Skip `canon_buf is None` (`colortex>=16` Voxy extension targets) |
| `studio/converter/validator.py` | modified | Check `MRTXExtendedUniforms&` / `MRTXShadowUniforms&` instead of raw `[[buffer(1/2)]]` |
| `studio/converter/vsh_lifter.py` | modified | Propagate `extra_samplers` referenced inside lifted `_mrtx_eval_vsh_varyings()` |
| `studio/tests/test_studio.py` | modified | Added 3 synthetic M3 regression tests covering all generic fixes |
| `PROGRESS.md` | modified | Updated header, added Prompt 050 entry, set next step to M4 |
| `docs/agent_logs/2026-12-25_050_gemini-helium-xhigh_universal_gbuffers_m3_4pack_sweep.md` | created | This handoff log |

## Verification (commands + real output)

```text
$ cd /home/ocean/MetalRTX && python3 -m unittest discover -s studio/tests -v
test_all_five_shader_families_and_device_targets ... ok
test_auto_repair_loop_and_lut_metadata ... ok
test_cli_invocation ... ok
test_convert_minivibrant_end_to_end ... ok
test_depth_helper_nested_parens_in_msl ... ok
test_exposure_varying_default_and_validator_rejects_black_final ... ok
test_fragcoord_multiout_sampler_helper_and_skipped_profile_pass ... ok
test_m1_formats_gaux_directives_and_drawbuffers ... ok
test_m1_universal_target_depthtex0_and_manifest_schema ... ok
test_m2_auto_repair_refuses_protected_geometry_builtins_and_z_math ... ok
test_m2_legacy_optifine_geometry_pack_universal ... ok
test_m2_modern_iris_geometry_pack_universal ... ok
test_m3_matrix_varyings_shared_ifdef_vertex_sampler_and_frag_matrices ... ok
test_m3_validator_vertex_buffer2_not_shadow_uniforms ... ok
test_m3_vsh_lifter_sampler_and_active_compute_deferral ... ok
test_safe_math_wrappers_and_finite_return_sanitizer ... ok
test_texcoord_rewrite_validator_vec4_and_lut_bundling ... ok
test_universal_sampler_binding_and_zero_unbound_samplers ... ok
test_v050_gbuffer_contract_safe_math_and_reinhard_gain ... ok
test_v051_fastmath_proof_bitmask_fp16_mrt_sanitizer ... ok
test_v052_comp_af_error_inicecaves_and_seus_matid_tolerance ... ok
test_v053_seus_sun_dir_comp_bloom_clamp_and_photon_vl_fallback ... ok
test_v060_live_ubos_vsh_lift_shadow2d_gdepthtex_and_seus_spheremap ... ok
test_validator_catches_bad_msl_and_leftovers ... ok
test_validator_catches_position_undeclared_out_and_directives ... ok
test_world0_override_high_pass_indices_and_recursive_options ... ok
test_include_expansion_and_cycle_detection ... ok
test_nested_zip_discovery_and_pass_order ... ok
test_profile_inheritance_and_lang_labels ... ok
test_get_index_and_post_convert_and_download ... ok

----------------------------------------------------------------------
Ran 30 tests in 52.161s

OK

$ git diff --check
(exit 0, clean)

$ git diff 22e21ff -- runtime/ | wc -l
0
```

4-pack final sweep (`task-372`, `python3 -u /tmp/opencode/m3_sweep.py`, Duration: 6m13s):
- `MakeUp-UltraFast-9.6b_universal`: PASSED | `val=True (e=0)` | converted=17 | auto_repaired=0 | mrt_passes=9 | deferred_v05_compute=0 | deferred_v06=0 | failed=0
- `BSL_v10.1.10_universal`: PASSED | `val=True (e=0)` | converted=22 | auto_repaired=1 | mrt_passes=6 | deferred_v05_compute=3 | deferred_v06=0 | failed=0
- `ComplementaryReimagined_r5.10.1_universal`: PASSED | `val=True (e=0)` | converted=20 | auto_repaired=11 | mrt_passes=12 | deferred_v05_compute=3 | deferred_v06=0 | failed=0
- `SEUS-Renewed-v1.0.1_universal`: PASSED | `val=True (e=0)` | converted=20 | auto_repaired=0 | mrt_passes=16 | deferred_v05_compute=0 | deferred_v06=0 | failed=0

## Blockers / Risks

- Host Linux environment lacks `xcrun metal`, so Apple Metal MSL compilation will be checked on macOS CI / iPad when Milestone M4/M5 runtime executes the prepared bundles.
- Inactive vertex samplers in the 4 packs' default profiles are stripped by `spirv-opt -O`, leaving `vsamp_slots=[]`; active vertex samplers (when profile options enable waving water/clouds) will be bound via `manifest["passes"][i]["vertex_inputs"]` once M4 lands.
- `MC_RENDER_STAGE_STARS`/`SUN`/`MOON` were auto-repaired as `0.0` on BSL/Complementary; M6 can inject real Iris `renderStage` enum constants if stage-dependent sky gating is needed.

## Next Step

- **Prompt 051 (Milestone M4):** Extend `runtime/Sources/MetalRTX/MRTXPackManager.{h,mm}` and `MetalRTX.mm` to load `format_version == 2` manifests, allocate real per-pack `colortex` pixel formats + ping-pong flip buffers, and bind compiled `gbuffers_*` vertex+fragment PSOs to Plan B RenderChunk replay passes (preserving the 6 locked public uniform struct ABIs and zero `id<MTLRenderPipelineReflection>`).

## Commit

- Commit message: `feat(studio): pass 4-pack universal shader sweep with generic Iris/OptiFine fixes (M3)`
- Push status: not pushed
