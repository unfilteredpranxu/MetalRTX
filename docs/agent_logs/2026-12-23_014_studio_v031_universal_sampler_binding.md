# Agent Log 014 — `MetalRTX Studio v0.3.1`: Universal Sampler Binding & Zero Unbound Samplers

- **Date:** 2026-12-23
- **Prompt:** Prompt 014 (`MetalRTX Studio v0.3.1`)
- **Exact Model:** Antigravity agent (inherited session model; no explicit model override specified in prompt)
- **Base Commit:** `b97c7ff` (`main`)

## Prompt Summary

Testing a real GLSL 120 shader pack in Studio v0.3 failed on `composite`, `composite2`–`6`, and `final` with:
`ERROR: ...: 'binding' : sampler/texture/image requires layout(binding=X)`
Fix universally:
1. Map all legacy OptiFine sampler aliases (`gcolor`, `gdepth`, `gnormal`, `composite`, `gaux1`–`4`, `shadow`/`watershadow`, `shadowcolor`, `noisetex`, `depthtex1`–`2`, `shadowtex0`–`1`, `shadowcolor0`–`1`, `colortex8`–`15`).
2. Handle multi-declarator comma-separated lines, precision/shadow/rect/cube/int/uint sampler types, `layout(...)` without `binding=`, and normalize `sampler2DShadow` → `sampler2D`.
3. Add a final catch-all sweep guaranteeing zero unbound `uniform sampler*` declarations can ever remain in any emitted `.frag`.
4. Bump version to `0.3.1` (and fix stale `Studio v0.2` text), add regression tests covered by the `verify-studio-metal` CI gate, re-verify `studio/tests` + Photon Shaders, log, and commit locally (do not push).

## Root Cause

- `BUFFER_ALIASES` / `ALL_KNOWN_SAMPLERS` in `studio/converter/contract.py` lacked `shadow`, `watershadow`, and `shadowcolor`.
- `_UNIFORM_DECL_RE` in `studio/converter/glsl_patcher.py` did not match `layout(...)` qualifiers without `binding=`, trailing `/* ... */` comments, or `sampler2DRect`/`samplerCube`/`isampler2D`/`usampler2D`, and unknown samplers or mixed multi-declarator lines left the raw unbound `uniform sampler*` declaration in the output `.frag`.

## Files Changed

- `studio/converter/contract.py` — Added `shadow` → `shadowtex0`, `watershadow` → `shadowtex0`, and `shadowcolor` → `shadowcolor0` to `BUFFER_ALIASES` and `ALL_KNOWN_SAMPLERS`.
- `studio/converter/glsl_patcher.py` — Extended `_UNIFORM_DECL_RE` (optional `layout(...)`, inline/trailing block comments, array suffixes); added `_SAMPLER_TYPE_RE` and `_UNBOUND_SAMPLER_LINE_RE`; split multi-declarators per identifier; normalized `sampler2DShadow`/`sampler2DRect`/`samplerCube`/`isampler2D`/`usampler2D` → `sampler2D` (with `samplerCube` 3D lookup `.xy` fallback); auto-bound unknown/custom samplers to safe `colortex0` fallback slots (`custom_sampler_autobound`); added final catch-all sweep guaranteeing zero unbound `uniform sampler*` lines; bumped header comment to `Studio v0.3.1`.
- `studio/__init__.py` — Bumped `__version__` to `"0.3.1"`.
- `studio/converter/pipeline.py` — Bumped `studio_version` to `"0.3.1"`.
- `studio/converter/preprocessor.py` — Fixed stale `Studio v0.2` text in deferred dimension reason to `Studio v0.3.1`.
- `studio/server.py`, `studio/web/index.html`, `studio/mclpack_convert.py` — Bumped version strings to `v0.3.1`.
- `studio/tests/build_family_fixtures.py` — Added `MakeUp-SEUS-1.0/shaders/composite1.fsh` exercising `gcolor`/`gdepth`/`gnormal`/`composite`/`gaux1`–`4`, comma-separated `colortex0, colortex1, depthtex0`, `noisetex`, `sampler2DShadow watershadow`, and `mediump sampler2D customNoiseTex` (compiled by `verify-studio-metal` in CI).
- `studio/tests/test_studio.py` — Added `test_universal_sampler_binding_and_zero_unbound_samplers` (including `layout(set = 0) uniform sampler2D layoutNoBindingTex;`), updated version assertions to `"0.3.1"`.
- `PROGRESS.md` — Recorded `Studio v0.3.1` verification and updated status.

## Verification Output

- `python3 -m py_compile` across all Studio modules & tests: **OK**.
- `python3 -m unittest discover -s studio/tests -v`: **`Ran 12 tests in 15.848s — OK`**.
- Real Photon Shaders (`python3 studio/mclpack_convert.py --input /home/ocean/Downloads/photon-src --output build/converted --zip --device-target ipad_a16`):
  - **`STATUS: PASSED`**, `studio_version: 0.3.1`
  - **`SUMMARY: {'converted': 26, 'skipped_by_profile': 1, 'deferred_v05_compute': 9, 'deferred': 173, 'failed': 0}`**
  - `spirv-opt -O`: `617,564 B → 420,040 B` (saved `197,524 B`)
  - **`VALIDATION: True, errors: 0, warnings: 0`**

## Blockers

- Host Pond OS lacks `xcrun` / `iPhoneOS.sdk`; Apple's real `xcrun -sdk iphoneos metal -std=ios-metal2.4 -Werror -c` check runs in GitHub Actions (`macos-15-intel`) once pushed.

## Next Step

1. Review commits and run `git push origin main` to trigger `verify-studio-metal` (all 5 families including `MakeUp_SEUS_Renewed/composite1.fsh`) and `build-runtime` (`MetalRTX.dylib` `v0.4.4`).
2. Retest the real GLSL 120 shader pack in `MetalRTX Studio v0.3.1` (`python3 -m studio.server`).
