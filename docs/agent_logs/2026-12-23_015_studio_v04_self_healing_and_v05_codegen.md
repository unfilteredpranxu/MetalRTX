# Agent Log 015 — MetalRTX Studio v0.4.0: Self-Healing Compiler Loop & v0.5 MRT/LUT Codegen

- **Date:** 2026-12-23
- **Model / Agent:** Antigravity (exact backend model ID not exposed in session metadata)
- **Branch / Base Commit:** `main` (base `a2d429f`, local commit follows — **not pushed**)
- **Task:** Prompt 015 — Upgrade `MetalRTX Studio` from `v0.3.1` to `v0.4.0` with real-pack root-cause fixes (`SEUS Renewed`, `MakeUp - Ultra Fast`, `Photon`), deterministic self-healing GLSL→SPIR-V compiler loop (`auto_repair.py`), and `MetalRTX v0.5` engine-ready codegen (native multi-target `MRTXFragOut` + structured 2D/3D LUT metadata) while preserving `v0.4` backward compatibility.

## Prompt Summary

1. **Task 1 — Fix All Real-Pack Errors Found in `/home/ocean/Downloads`:**
   - Scan all passes + `shaders.properties` for OptiFine/Iris built-in directive constants (`noiseTextureResolution`, `shadowMapResolution`, `shadowDistance`, `shadowIntervalSize`, `sunPathRotation`, `wetnessHalflife`, `drynessHalflife`, `eyeBrightnessHalflife`, `centerDepthHalflife`, `ambientOcclusionLevel`, `shadowHPL`, `shadowHardwareFiltering*`, `generateShadowMipmap`, etc.) and inject referenced-but-undeclared constants with pack value or OptiFine default.
   - Fix general root cause of SEUS Renewed `final.frag:669` (`unexpected INTCONSTANT, expecting COMMA or SEMICOLON`).
   - Fix general root cause of MakeUp - Ultra Fast `composite.frag:117` (`'volumetricLightColor' : redefinition`).
2. **Task 2 — Deterministic Self-Healing Compiler Loop (`studio/converter/auto_repair.py` & `pipeline.py`):**
   - Up to 4 repair iterations per pass on `glslangValidator` failure, logging applied repair tags: `auto_repaired_undeclared`, `auto_repaired_redefinition`, `auto_repaired_binding`, `auto_repaired_type`.
   - Never emit a broken `.mclpack`: isolate truly unsupported passes after max retries as `deferred_v06` (and emit a safe passthrough `final_passthrough.metal` if 0 passes converted).
3. **Task 3 — `v0.5` Engine-Ready Codegen & Studio `0.4.0` Bump:**
   - Add `runtime_target` (`"v0.5"` default, `"v0.4"` legacy compat) in CLI, HTTP API, and Web UI (`Runtime: MetalRTX v0.5 (MRT + LUTs) / v0.4.4 (Compat)`).
   - Emit `struct MRTXFragOut { float4 color0 [[color(0)]]; ... };` for non-final multi-output passes (`0..7`) in `v0.5` mode with exact `output_targets` in `manifest.json`.
   - Record structured 2D/3D LUT metadata (`luts`) parsed from `shaders.properties` `texture.*` declarations.
   - Bump Studio version to `0.4.0` across all modules, UI, CLI, server, README, and Dockerfile comment.
4. **Task 4 — Tests, Apple CI Gate & Real-Pack Sweep:**
   - Add unit/regression tests for `auto_repair`, LUT metadata, nested-paren depth rewrite, and `v0.5` MRT vs `v0.4` compat.
   - Update `verify-studio-metal` in `.github/workflows/build-runtime.yml` to compile both `v0.5` MRT and `v0.4` compat fixtures with `xcrun -sdk iphoneos metal -std=ios-metal2.4 -Werror -c`.
   - Verify `0` failed and `validator.py: PASSED (0 errors, 0 warnings)` on every shader pack in `/home/ocean/Downloads`.

## Root Causes Discovered & Fixed

1. **SEUS Renewed `composite` / `composite2` / `composite3` (`'noiseTextureResolution' : undeclared identifier`):**
   - `_CONST_SPECIAL_IRIS_RE` in `glsl_patcher.py` commented out `const int noiseTextureResolution = 64;` (and other OptiFine constants) even when referenced by shader code.
   - **Fix:** Added `OPTIFINE_DEFAULT_CONSTANTS` in `contract.py`, pack-wide `_scan_optifine_constants()` in `properties_parser.py`, per-pass constant capture in `glsl_patcher.py`, and automatic header injection of any referenced-but-undeclared OptiFine constant (pack value first, OptiFine default fallback).
2. **SEUS Renewed `final.frag:669` (`syntax error, unexpected INTCONSTANT, expecting COMMA or SEMICOLON`):**
   - `TONEMAP_OPERATOR` enum option (`[SEUSTonemap HableTonemap ACESTonemap ACESTonemap2]`) caused `glsl_patcher.py` to emit `#define SEUSTonemap 0`, rewriting `vec3 SEUSTonemap(vec3 color)` into `vec3 0(vec3 color)`.
   - **Fix:** Detect enum options whose allowed identifiers match declared GLSL function names (`func_selector_enum_macros`) and preserve their `#define` natively instead of lowering them to `constant_id` integers (`func_enum_macro_preserved`).
3. **MakeUp - Ultra Fast `composite.frag:117` (`'volumetricLightColor' : redefinition`):**
   - Two mutually exclusive `#if` branches both declared `varying vec3 volumetricLightColor;`; hoisting them both into `fallback_globals` emitted duplicate declarations.
   - **Fix:** Deduplicate all `in_decls`, `fallback_globals`, and `struct_fallback_varyings` using `seen_fallback_names` in `glsl_patcher.py`.
4. **MakeUp - Ultra Fast `shaders/deferred.metal:82` (`unbalanced delimiter ')'` — caught by `validator.py`):**
   - `_rewrite_depth0_samples` in `msl_compiler.py` used `[^,\)]*\)`, which truncated nested parentheses inside `_mrtx_tex_depthtex0.sample(_mrtx_near_samp, in.uv, level(0.0))` and left a dangling `)`.
   - **Fix:** Replaced regex truncation with balanced-paren argument parsing via `_split_top_level_args()`.
5. **SEUS Renewed `composite2.frag:1828` (`'gl_Fog' : undeclared identifier`):**
   - Legacy GLSL 120 `gl_Fog.color.rgb` was not lowered, and `auto_repair` initially emitted `float gl_Fog = 0.0;` which hit GLSL's reserved `gl_` prefix rule.
   - **Fix:** Lowered `gl_Fog.{color,density,start,end,scale}` in `glsl_patcher.py` (`gl_fog_fallback`) and guarded `auto_repair.py` so it never declares globals starting with `gl_` (while mapping `gl_Fog.*` if encountered).

## Files Created / Modified

- Created:
  - `studio/converter/auto_repair.py` — deterministic self-healing GLSL 450 repair loop (`MAX_REPAIR_ITERATIONS = 4`)
  - `docs/agent_logs/2026-12-23_015_studio_v04_self_healing_and_v05_codegen.md` (this file)
- Modified:
  - `studio/__init__.py` (`0.4.0`)
  - `studio/converter/contract.py` (`RUNTIME_TARGETS`, `DEFAULT_RUNTIME_TARGET`, `MRTX_MRT_STRUCT_NAME`, `OPTIFINE_DEFAULT_CONSTANTS`)
  - `studio/converter/properties_parser.py` (`_parse_lut_descriptor`, `lut_metadata`, `_scan_optifine_constants`, `optifine_constants`)
  - `studio/converter/glsl_patcher.py` (OptiFine constant capture/injection, `func_selector_enum_macros`, deduplicated `fallback_globals`, `gl_Fog.*` lowering, `sampler3d_names`, `runtime_target` handling, version `v0.4.0`)
  - `studio/converter/msl_compiler.py` (balanced-paren `_rewrite_depth0_samples`, `auto_repair` loop integration, `v0.5` `MRTXFragOut` multi-output emission, version `v0.4.0`)
  - `studio/converter/validator.py` (accepts `fragment MRTXFragOut`, checks `struct MRTXFragOut` `[[color(0..7)]]`, rejects MRT on `is_final`, validates `output_targets`)
  - `studio/converter/pipeline.py` (`runtime_target`, `luts`, `output_targets`, `auto_repaired`/`mrt_passes`/`deferred_v06` summary stats, `deferred_v06` isolation, passthrough `final_passthrough.metal` safety fallback, version `0.4.0`)
  - `studio/converter/preprocessor.py` (updated deferred-dimension message to `Studio v0.4.0`)
  - `studio/mclpack_convert.py` (`--runtime-target {v0.5,v0.4}`, `--no-auto-repair`, updated CLI summary, version `v0.4.0`)
  - `studio/server.py` (`runtime_targets`/`default_runtime_target` in `/api/health`, `runtime_target` in `/api/convert`, version `v0.4.0`)
  - `studio/web/index.html` (`Runtime` target selector, `Auto-Repaired` / `Converted (MRT)` / `Deferred v0.6` UI badges & stats, version `v0.4.0`)
  - `studio/README_WEB.md` (updated for `v0.4.0` + `runtime_target`)
  - `studio/Dockerfile` (version comment `v0.4.0`)
  - `studio/tests/build_family_fixtures.py` (added OptiFine constant, duplicate `varying`, `texture2DLod(depthtex0, ..., 0.0)`, `gl_Fog`, and function-selector enum macro coverage)
  - `studio/tests/test_studio.py` (updated `v0.5` MRT assertions + added `test_auto_repair_loop_and_lut_metadata` & `test_depth_helper_nested_parens_in_msl`)
  - `.github/workflows/build-runtime.yml` (compiles all 5 family fixtures in `v0.5` MRT mode + `MakeUp_SEUS_Renewed` in `v0.4` compat mode through `xcrun -sdk iphoneos metal -std=ios-metal2.4 -Werror -c`, expects `>= 12` `.metal` files)
  - `PROGRESS.md`

## Verification Results

### 1. Syntax & CI YAML
- `python3 -m py_compile studio/__init__.py studio/mclpack_convert.py studio/server.py studio/converter/*.py studio/tests/*.py` → **OK**
- `yaml.safe_load(open('.github/workflows/build-runtime.yml'))` → **YAML OK**

### 2. Unit & Integration Test Suite
- `python3 -m unittest discover -s studio/tests -v` → **`Ran 14 tests in 20.282s — OK`**

### 3. Real-Pack Sweep (`/home/ocean/Downloads`)

| Pack | Runtime Target | Status | Converted | Auto-Repaired | MRT | Skipped (`#error`) | Compute v0.5 | Deferred v0.6 | Deferred v0.5 | Failed | `validator.py` | LUTs | `spirv-opt -O` |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|---:|---|
| `photon-src` | `v0.5` | **PASSED** | `26` | `0` | `5` | `1` | `9` | `0` | `173` | **`0`** | `True` (`0e/0w`) | `7` | `617,564 → 420,040 B` (`-197,524 B`) |
| `SEUS-Renewed-v1.0.1.zip` | `v0.5` | **PASSED** | `8` | `0` | `4` | `0` | `0` | `0` | `55` | **`0`** | `True` (`0e/0w`) | `3` | `264,932 → 173,088 B` (`-91,844 B`) |
| `SEUS-Renewed-v1.0.1.zip` | `v0.4` | **PASSED** | `8` | `0` | `0` | `0` | `0` | `0` | `55` | **`0`** | `True` (`0e/0w`) | `3` | `264,932 → 173,088 B` (`-91,844 B`) |
| `MakeUp-UltraFast-9.6.zip` | `v0.5` | **PASSED** | `5` | `0` | `3` | `0` | `0` | `0` | `75` | **`0`** | `True` (`0e/0w`) | `5` | `83,752 → 32,888 B` (`-50,864 B`) |

## Blockers & Notes

- **Local host lacks `xcrun` / `iPhoneOS.sdk`:** Full Apple `xcrun -sdk iphoneos metal -std=ios-metal2.4 -Werror -c` compilation of both `v0.5` MRT and `v0.4` compat `.metal` outputs runs in `.github/workflows/build-runtime.yml` (`verify-studio-metal` job on `macos-15-intel`) upon push.
- **Unpushed commits:** Local branch `main` is ahead of `origin/main` (`1d2669e`); do NOT push until reviewed.
- `runtime/` was untouched per Prompt 015 scope; `MetalRTX v0.5` runtime implementation is the next phase to consume `MRTXFragOut` multi-MRT passes and `luts` metadata natively.

## Exact Next Step

1. Review local commits and run `git push origin main` to trigger `.github/workflows/build-runtime.yml` (`verify-studio-metal` compiling both `v0.5` MRT and `v0.4` compat fixtures with `xcrun -sdk iphoneos metal -Werror`, plus `build-runtime` for `MetalRTX.dylib` `v0.4.4`).
2. Test `build/` packages generated with `runtime_target=v0.4` on iPad A16 (`MetalRTX v0.4.4`), then build `MetalRTX v0.5` runtime support for multi-target `MRTXFragOut` color attachments and native 2D/3D LUT loading.
